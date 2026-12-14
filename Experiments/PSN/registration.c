// Exercise the private registration helper and its real terminal callback
// from the pinned export. The network entry points use local test doubles.
#define chiaki_regist_start test_regist_start
#define chiaki_regist_stop test_regist_stop
#define chiaki_regist_fini test_regist_fini
#define chiaki_rudp_init test_rudp_init
#define chiaki_rudp_fini test_rudp_fini
#define chiaki_get_regist_info test_regist_info
#define holepunch_session_create_offer test_offer
#define chiaki_holepunch_session_punch_hole test_data
#define chiaki_holepunch_main_thread_cancel test_interrupt
#include "session.c"

#include <dispatch/dispatch.h>
#include <errno.h>
#include <fcntl.h>
#include <pthread.h>

enum Scenario { MATCH, WRONG, UNBOUND, EMPTY_ID, MISSING_HOST, FAILED, CANCEL, TIMEOUT, NO_THREAD,
                NO_RUDP, STOP_REGISTER, NO_OFFER, STOP_OFFER, STOP_DATA };
static enum Scenario scenario;
static unsigned stopped, joined;
static dispatch_semaphore_t release_callback;
static dispatch_semaphore_t blocked;
static pthread_t worker;
static const uint8_t paired[6] = {2, 0, 0, 0, 0, 1};

static void wait_for(dispatch_semaphore_t signal) {
    assert(dispatch_semaphore_wait(signal, dispatch_time(DISPATCH_TIME_NOW, 2*NSEC_PER_SEC)) == 0);
}

static void *terminal(void *arg) {
    ChiakiRegist *regist = arg;
    ChiakiSession *owner = regist->cb_user;
    ChiakiRegisteredHost reply = {0};
    memcpy(reply.server_mac, paired, sizeof(paired));
    if (scenario == WRONG) reply.server_mac[5] ^= 1;
    ChiakiRegistEvent event = {.type = CHIAKI_REGIST_EVENT_TYPE_FINISHED_SUCCESS, .registered_host = &reply};
    if (scenario == EMPTY_ID) memset(reply.server_mac, 0, sizeof(reply.server_mac));
    if (scenario == MISSING_HOST) event.registered_host = NULL;
    if (scenario == FAILED) event.type = CHIAKI_REGIST_EVENT_TYPE_FINISHED_FAILED;
    if (scenario == CANCEL || scenario == TIMEOUT || scenario == STOP_REGISTER) {
        // Force a late callback after stop, exactly when join needs the
        // mutex to be available. Never leave a hung test on regression.
        if (scenario == STOP_REGISTER) dispatch_semaphore_signal(blocked);
        wait_for(release_callback);
        assert(chiaki_mutex_trylock(&owner->state_mutex) == CHIAKI_ERR_SUCCESS);
        chiaki_mutex_unlock(&owner->state_mutex);
        event.type = CHIAKI_REGIST_EVENT_TYPE_FINISHED_CANCELED;
    }
    regist->cb(&event, owner);
    return NULL;
}

ChiakiErrorCode test_regist_start(ChiakiRegist *regist, ChiakiLog *log, const ChiakiRegistInfo *info,
                                 ChiakiRegistCb callback, void *user) {
    (void)log; (void)info;
    if (scenario == NO_THREAD) return CHIAKI_ERR_THREAD;
    regist->cb = callback;
    regist->cb_user = user;
    if (scenario == CANCEL) ((ChiakiSession *)user)->should_stop = true;
    return pthread_create(&worker, NULL, terminal, regist) == 0 ? CHIAKI_ERR_SUCCESS : CHIAKI_ERR_THREAD;
}
void test_regist_stop(ChiakiRegist *regist) {
    (void)regist;
    assert(++stopped == 1 && !joined);
    dispatch_semaphore_signal(release_callback);
}
void test_regist_fini(ChiakiRegist *regist) {
    (void)regist;
    assert(stopped && ++joined == 1 && pthread_join(worker, NULL) == 0);
}

// Only the two worker exits below may reach this code. Neither supplies
// registration success or a network socket.
static char placeholder;
static int control_pair[2];
ChiakiRudp test_rudp_init(chiaki_socket_t *socket, ChiakiLog *log) {
    (void)log;
    assert(socket && *socket == control_pair[0]);
    assert(scenario == NO_RUDP || scenario == STOP_REGISTER);
    return scenario == NO_RUDP ? NULL : (ChiakiRudp)&placeholder;
}
ChiakiErrorCode test_rudp_fini(ChiakiRudp rudp) {
    assert(rudp == (ChiakiRudp)&placeholder);
    assert(close(control_pair[0]) == 0);
    return CHIAKI_ERR_SUCCESS;
}
ChiakiHolepunchRegistInfo test_regist_info(ChiakiHolepunchSession handle) {
    assert(handle && scenario == STOP_REGISTER);
    return (ChiakiHolepunchRegistInfo){0};
}

static unsigned offers, connections, interrupts;
ChiakiErrorCode test_offer(ChiakiHolepunchSession handle) {
    assert(handle && ++offers == 1);
    if (scenario == NO_OFFER) return CHIAKI_ERR_HOST_DOWN;
    if (scenario == STOP_OFFER) {
        dispatch_semaphore_signal(blocked);
        wait_for(release_callback);
    }
    return CHIAKI_ERR_SUCCESS; // late success must not override a stop
}
ChiakiErrorCode test_data(ChiakiHolepunchSession handle, ChiakiHolepunchPortType port) {
    assert(handle && port == CHIAKI_HOLEPUNCH_PORT_TYPE_DATA);
    assert(scenario == STOP_DATA && ++connections == 1);
    dispatch_semaphore_signal(blocked);
    wait_for(release_callback);
    return CHIAKI_ERR_SUCCESS;
}
void test_interrupt(ChiakiHolepunchSession handle, bool stop_thread) {
    assert(handle && stop_thread && ++interrupts == 1);
    dispatch_semaphore_signal(release_callback);
}
static void *open_data(void *arg) {
    ChiakiSession *session = arg;
    chiaki_mutex_lock(&session->state_mutex);
    ChiakiErrorCode result = ld_psn_open_data(session);
    assert(result == (scenario == NO_OFFER ? CHIAKI_ERR_HOST_DOWN : CHIAKI_ERR_CANCELED));
    assert(!session->ld_psn_opening_data);
    chiaki_mutex_unlock(&session->state_mutex);
    return NULL;
}

static void worker_tests(ChiakiLog *log) {
    for (scenario = NO_RUDP; scenario <= STOP_DATA; ++scenario) {
        stopped = joined = offers = connections = interrupts = 0;
        blocked = dispatch_semaphore_create(0);
        release_callback = dispatch_semaphore_create(0);
        ChiakiSession session;
        ChiakiConnectInfo info = {.ps5 = true, .holepunch_session = chiaki_holepunch_session_init("", log)};
        assert(info.holepunch_session && chiaki_session_init(&session, &info, log) == CHIAKI_ERR_SUCCESS);
        if (scenario == NO_RUDP || scenario == STOP_REGISTER) {
            assert(socketpair(AF_UNIX, SOCK_DGRAM, 0, control_pair) == 0);
            chiaki_socket_t *control = chiaki_get_holepunch_sock(session.holepunch_session,
                                                                 CHIAKI_HOLEPUNCH_PORT_TYPE_CTRL);
            *control = control_pair[0];
            assert(chiaki_session_start(&session) == CHIAKI_ERR_SUCCESS);
            if (scenario == STOP_REGISTER) {
                wait_for(blocked);
                assert(chiaki_session_stop(&session) == CHIAKI_ERR_SUCCESS);
            }
            assert(chiaki_session_join(&session) == CHIAKI_ERR_SUCCESS);
            assert(*control == (scenario == NO_RUDP ? control_pair[0] : CHIAKI_INVALID_SOCKET));
            assert(fcntl(control_pair[0], F_GETFD) >= 0);
            assert(joined == (scenario == STOP_REGISTER) && stopped == joined);
            assert(session.quit_reason == (scenario == NO_RUDP ? CHIAKI_QUIT_REASON_SESSION_REQUEST_UNKNOWN :
                                           CHIAKI_QUIT_REASON_PSN_REGIST_FAILED));
        } else {
            pthread_t setup;
            assert(pthread_create(&setup, NULL, open_data, &session) == 0);
            if (scenario != NO_OFFER) {
                wait_for(blocked);
                assert(chiaki_session_stop(&session) == CHIAKI_ERR_SUCCESS);
            }
            assert(pthread_join(setup, NULL) == 0);
            assert(offers == 1 && connections == (scenario == STOP_DATA) && interrupts == (scenario != NO_OFFER));
        }
        chiaki_session_fini(&session);
        if (scenario == NO_RUDP || scenario == STOP_REGISTER) {
            assert(fcntl(control_pair[0], F_GETFD) < 0 && errno == EBADF);
            assert(close(control_pair[1]) == 0);
        }
        dispatch_release(release_callback);
        dispatch_release(blocked);
    }
}

int main(void) {
    alarm(12);
    assert(chiaki_lib_init() == CHIAKI_ERR_SUCCESS);
    ChiakiLog silent;
    chiaki_log_init(&silent, 0, NULL, NULL);
    for (scenario = MATCH; scenario <= NO_THREAD; ++scenario) {
        stopped = joined = 0;
        release_callback = dispatch_semaphore_create(0);
        ChiakiSession session = {.log = &silent};
        session.connect_info.ps5 = true;
        if (scenario != UNBOUND) memcpy(session.ld_psn_expected_mac, paired, sizeof(paired));
        assert(chiaki_mutex_init(&session.state_mutex, false) == CHIAKI_ERR_SUCCESS);
        assert(chiaki_cond_init(&session.state_cond) == CHIAKI_ERR_SUCCESS);
        assert(chiaki_mutex_lock(&session.state_mutex) == CHIAKI_ERR_SUCCESS);
        ChiakiRegistInfo info = {0};
        ChiakiRegist regist = {0};
        ChiakiErrorCode result = ld_psn_register(&session, &regist, &info, scenario == TIMEOUT ? 10 : 1500);
        assert(result == (scenario == TIMEOUT ? CHIAKI_ERR_TIMEOUT :
                          scenario == NO_THREAD ? CHIAKI_ERR_THREAD : CHIAKI_ERR_SUCCESS));
        assert(session.psn_regist_succeeded == (scenario == MATCH));
        assert(session.ld_psn_rejected_console == (scenario == WRONG));
        if (scenario != MATCH && scenario != NO_THREAD) {
            assert(session.should_stop && session.quit_reason == CHIAKI_QUIT_REASON_PSN_REGIST_FAILED);
        }
        assert(joined == (scenario != NO_THREAD) && stopped == joined);
        assert(chiaki_mutex_unlock(&session.state_mutex) == CHIAKI_ERR_SUCCESS);
        chiaki_cond_fini(&session.state_cond);
        chiaki_mutex_fini(&session.state_mutex);
        dispatch_release(release_callback);
    }
    puts("Nine offline PSN registration scenarios passed with synthetic worker callbacks.");
    worker_tests(&silent);
    puts("Five offline worker checks passed for initialization failure, stop and join.");
    alarm(0);
}
