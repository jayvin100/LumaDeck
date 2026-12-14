// Exercise the pinned create/start notification loops and finalizer. Supply
// a synthetic HTTP response and queued messages in place of all network I/O.
#include <assert.h>
#include <errno.h>
#include <fcntl.h>
#include <stdarg.h>
#include <stdlib.h>
#include <unistd.h>
#include <curl/curl.h>
#include <chiaki/thread.h>

static void *write_data;
static unsigned requests, joins, failures;
static ChiakiMutex *tracked;
static int depth;
static bool interrupt_next_event, interrupted;
static void *owned[4];

static void check(bool ok, const char *label) {
    if (!ok) {
        ++failures;
        fprintf(stderr, "Offline lifecycle failed: %s\n", label);
    }
}

static void observe_free(void *allocation) {
    for (size_t i = 0; i < sizeof(owned)/sizeof(*owned); ++i)
        if (owned[i] == allocation) owned[i] = NULL;
    free(allocation);
}

static ChiakiErrorCode observe_lock(ChiakiMutex *mutex);
static ChiakiErrorCode observe_unlock(ChiakiMutex *mutex) {
    if (mutex == tracked) {
        // Detect an unbalanced unlock without invoking undefined behavior.
        if (depth == 0) {
            check(false, "state mutex unlocked twice");
            return CHIAKI_ERR_UNKNOWN;
        }
        --depth;
    }
    return chiaki_mutex_unlock(mutex);
}
static CURLcode fixture_perform(CURL *curl);
static CURLcode fixture_option(CURL *curl, CURLoption option, ...) {
    (void)curl;
    if (option == CURLOPT_WRITEDATA) {
        va_list args;
        va_start(args, option);
        write_data = va_arg(args, void *);
        va_end(args);
    }
    return CURLE_OK;
}
static ChiakiErrorCode fixture_thread(ChiakiThread *, ChiakiThreadFunc, void *);
static ChiakiErrorCode fixture_join(ChiakiThread *, void **);
static ChiakiErrorCode fixture_name(ChiakiThread *thread, const char *name) {
    (void)thread; (void)name;
    return CHIAKI_ERR_SUCCESS;
}
#undef curl_easy_perform
#undef curl_easy_setopt
#define curl_easy_perform fixture_perform
#define curl_easy_setopt fixture_option
#define chiaki_thread_create fixture_thread
#define chiaki_thread_join fixture_join
#define chiaki_thread_set_name fixture_name
#define chiaki_mutex_lock observe_lock
#define chiaki_mutex_unlock observe_unlock
#define free observe_free
#include "remote/holepunch.c"
#undef free
#undef chiaki_mutex_lock
#undef chiaki_mutex_unlock

static Session *active;
static ChiakiLog silent;
static ChiakiErrorCode observe_lock(ChiakiMutex *mutex) {
    ChiakiErrorCode result = chiaki_mutex_lock(mutex);
    if (result == CHIAKI_ERR_SUCCESS && mutex == tracked) {
        ++depth;
        if (interrupt_next_event && requests > 0 && !interrupted) {
            interrupted = true;
            chiaki_holepunch_main_thread_cancel(active, true);
        }
    }
    return result;
}

static ChiakiErrorCode fixture_thread(ChiakiThread *thread, ChiakiThreadFunc action, void *arg) {
    assert(active && arg == active && thread == &active->ws_thread && action == websocket_thread_func);
    active->state |= SESSION_STATE_WS_OPEN;
    return CHIAKI_ERR_SUCCESS;
}
static ChiakiErrorCode fixture_join(ChiakiThread *thread, void **value) {
    assert(thread == &active->ws_thread && !value);
    ++joins;
    return CHIAKI_ERR_SUCCESS;
}

static CURLcode fixture_perform(CURL *curl) {
    (void)curl;
    ++requests;
    if (!write_data) return CURLE_COULDNT_CONNECT;
    char body[] = "{\"remotePlaySessions\":[{\"sessionId\":\"00000000-0000-4000-8000-000000000000\","
                  "\"members\":[{\"accountId\":1}]}]}";
    assert(curl_write_cb(body, 1, sizeof(body)-1, write_data) == sizeof(body)-1);
    write_data = NULL;
    return CURLE_OK;
}

static Session *begin(bool cancel) {
    active = chiaki_holepunch_session_init("offline", &silent);
    assert(active);
    tracked = &active->state_mutex;
    depth = 0;
    joins = requests = 0;
    write_data = NULL;
    interrupt_next_event = cancel;
    interrupted = false;
    owned[0] = active->ws_notification_queue;
    chiaki_holepunch_session_set_ws_fqdn_override(active, "offline.invalid");
    return active;
}

static void notify(Session *s, NotificationType type, const char *value) {
    json_object *json = json_tokener_parse(value);
    assert(json);
    Notification *notification = newNotification(type, json, NULL, 0);
    assert(notification);
    enqueueNq(s->ws_notification_queue, notification);
}

static void finish(Session *s) {
    check(!interrupt_next_event || interrupted, "cancel injection missed");
    check(depth == 0, "state mutex held on return");
    if (depth == 1) chiaki_mutex_unlock(tracked);
    tracked = NULL;
    bool join_due = s->ws_thread_created;
    chiaki_holepunch_session_fini(s);
    check(joins == (unsigned)join_due, "worker join count");
    for (unsigned i = 0; i < 4; ++i) {
        check(owned[i] == NULL, "unreleased queue or offer");
        owned[i] = NULL;
    }
    active = NULL;
}

static void create(bool cancel, bool malformed) {
    Session *s = begin(cancel);
    notify(s, NOTIFICATION_TYPE_SESSION_CREATED, malformed ? "{}" : "{\"to\":{\"onlineId\":\"fixture\"}}");
    notify(s, NOTIFICATION_TYPE_MEMBER_CREATED, "{}");
    ChiakiErrorCode result = chiaki_holepunch_session_create(s);
    check(result == (cancel ? CHIAKI_ERR_CANCELED : malformed ? CHIAKI_ERR_UNKNOWN : CHIAKI_ERR_SUCCESS),
          "create outcome");
    check(requests == 1, "unnecessary create status fetch");
    finish(s);
}

static void start(bool cancel, bool mismatch) {
    Session *s = begin(cancel);
    s->state |= SESSION_STATE_CREATED | SESSION_STATE_CUSTOMDATA1_RECEIVED;
    s->session_id_header = strdup("fixture");
    uint8_t device[32];
    memset(device, mismatch ? 0xbb : 0xaa, sizeof(device));
    notify(s, NOTIFICATION_TYPE_MEMBER_CREATED,
           "{\"body\":{\"data\":{\"members\":[{\"deviceUniqueId\":\""
           "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\"}]}}}");
    ChiakiErrorCode result = chiaki_holepunch_session_start(s, device, CHIAKI_HOLEPUNCH_CONSOLE_TYPE_PS5);
    check(result == (cancel ? CHIAKI_ERR_CANCELED : mismatch ? CHIAKI_ERR_UNKNOWN : CHIAKI_ERR_SUCCESS),
          "start outcome");
    check(requests == 1, "unnecessary start status fetch");
    finish(s);
}

static void discarded_offer(void) {
    Session *s = begin(false);
    int pair[4];
    assert(socketpair(AF_UNIX, SOCK_DGRAM, 0, pair) == 0);
    assert(socketpair(AF_UNIX, SOCK_DGRAM, 0, pair + 2) == 0);
    s->ipv4_sock = pair[0];
    s->ipv6_sock = pair[1];
    s->ctrl_sock = pair[2];
    s->data_sock = pair[3];
    s->our_offer_msg = owned[1] = calloc(1, sizeof(*s->our_offer_msg));
    s->our_offer_msg->conn_request = owned[2] = calloc(1, sizeof(*s->our_offer_msg->conn_request));
    s->local_candidates = owned[3] = calloc(2, sizeof(*s->local_candidates));
    finish(s);
    for (int i = 0; i < 4; ++i) {
        bool open = fcntl(pair[i], F_GETFD) >= 0;
        check(!open && errno == EBADF, "discarded offer socket still open");
        if (open) close(pair[i]);
    }
}

static void no_candidates(void) {
    Session *s = begin(false);
    Candidate local[2] = {0}, remote = {0}, selected = {0};
    chiaki_socket_t socket = CHIAKI_INVALID_SOCKET;
    check(check_candidates(s, local, &remote, 0, &socket, &selected) == CHIAKI_ERR_NETWORK,
          "empty candidate setup");
    check(CHIAKI_SOCKET_IS_INVALID(socket) && !requests, "unexpected candidate connection");
    finish(s);
}

static void no_session_id(void) {
    Session *s = begin(false);
    s->ws_open = s->ws_thread_created = true;
    finish(s);
    check(!requests, "deletion without a session identifier");
}

int main(void) {
    alarm(8);
    chiaki_log_init(&silent, 0, NULL, NULL);
    create(false, false);
    create(true, false);
    create(false, true);
    start(false, false);
    start(true, false);
    start(false, true);
    discarded_offer();
    no_candidates();
    no_session_id();
    alarm(0);
    if (failures) return 1;
    puts("Offline PSN notification, cancellation, identity and offer cleanup checks passed.");
    return 0;
}
