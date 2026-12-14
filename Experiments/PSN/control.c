// Use the production C ABI. Substitute every service, console and stream
// operation at compile time. No URL, actual grant or network access is needed.
#define chiaki_ld_list_devices test_devices
#define chiaki_holepunch_upnp_discover forbidden_discovery
#define chiaki_holepunch_session_create test_create
#define holepunch_session_create_offer test_offer
#define chiaki_holepunch_session_start test_request
#define chiaki_holepunch_session_punch_hole test_control
#define chiaki_holepunch_main_thread_cancel test_interrupt
#define chiaki_session_start test_start
#define chiaki_session_stop test_stop
#define chiaki_session_join test_join
#define chiaki_session_goto_bed test_rest
#include "../../Sources/CTransport/Transport.c"
#include <assert.h>
#include <stdio.h>

enum DeviceList { Enabled, Empty, Disabled, Missing, WrongType, Duplicate, Malformed, Oversized, Error };
enum Step { Create, Offer, Request, Control, Start, Complete };
enum Gate { Allow, DenyInitially, DenyOnRecheck, CancelOnRecheck };
static const uint8_t test_mac[6] = {2, 0, 0, 0, 0, 1}, account[8] = {1}, choice[32] = {2};
static const char synthetic[] = "offline";

static struct {
    LDSession *owner;
    enum DeviceList list;
    enum Step next, fail_at, interrupt_at;
    enum Gate gate;
    unsigned lookups, choices, gates, interrupts, stops, joins, rests;
    int status;
    bool cancelled, cancel_during_lookup;
    pthread_t worker;
    dispatch_semaphore_t blocked, released, finish;
} trace;

static void wait_for(dispatch_semaphore_t event) {
    assert(dispatch_semaphore_wait(event, dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC)) == 0);
}

static bool stopped_lookup(void *context) {
    assert(context == &trace);
    return trace.cancelled;
}
static const LDPSNLookup lookup = {&trace, stopped_lookup};

ChiakiErrorCode test_devices(const char *grant, ChiakiHolepunchConsoleType type,
                             ChiakiHolepunchDeviceInfo **out, size_t *count, ChiakiLog *log,
                             void *ctx, bool (*cancelled)(void *)) {
    assert(!strcmp(grant, synthetic) && type == CHIAKI_HOLEPUNCH_CONSOLE_TYPE_PS5 && log == &psn_log);
    assert(!cancelled(ctx));
    trace.lookups++;
    if (trace.cancel_during_lookup) {
        trace.cancelled = true;
        assert(cancelled(ctx)); // late success still must not publish choices
    }
    if (trace.list == Error) return CHIAKI_ERR_HOST_DOWN;
    if (trace.list == Empty) return CHIAKI_ERR_SUCCESS;
    *count = trace.list == Oversized ? 65 : 2;
    ChiakiHolepunchDeviceInfo *list = *out = calloc(*count, sizeof(**out));
    assert(list);
    for (size_t i = 0; i < *count; ++i) {
        list[i].type = type;
        memset(list[i].device_name, 'x', sizeof(list[i].device_name)); // identical, unterminated
        list[i].device_uid[0] = (uint8_t)(i + 1);
        list[i].remoteplay_enabled = true;
    }
    switch (trace.list) {
        case Disabled: list[1].remoteplay_enabled = false; break;
        case Missing: list[1].device_uid[0] = 3; break;
        case WrongType: list[1].type = CHIAKI_HOLEPUNCH_CONSOLE_TYPE_PS4; break;
        case Duplicate: list[1] = list[0]; list[1].remoteplay_enabled = false; break;
        case Malformed: list[1].device_uid[0] = 0; break;
        default: break;
    }
    return CHIAKI_ERR_SUCCESS;
}

static void collect(void *ctx, const uint8_t *uid, const char *name) {
    assert(ctx == &trace && strlen(name) == sizeof(((ChiakiHolepunchDeviceInfo *)0)->device_name));
    assert(uid[0] == ++trace.choices);
}

static void event(void *ctx, int status) {
    assert(ctx == &trace);
    trace.status = status;
}
static bool video(void *ctx, const uint8_t *bytes, size_t length, int32_t lost, bool recovered, LDVideoTiming timing) {
    (void)ctx; (void)bytes; (void)length; (void)lost; (void)recovered; (void)timing;
    return true;
}
static const LDCallbacks callbacks = {.context = &trace, .event = event, .video = video};

static LDSession *prepare(void) {
    return ld_psn_prepare(synthetic, test_mac, test_mac, account, account, choice, 20000, callbacks, lookup);
}

static void identity(void) {
    char buffer[256];
    assert(!ld_psn_device_id(NULL, 0) && !ld_psn_device_id(buffer, 1) && !buffer[0]);
    assert(ld_psn_device_id(buffer, sizeof(buffer)) && strlen(buffer) == CHIAKI_DUID_STR_SIZE - 1);
    wipe(buffer, sizeof(buffer));
    assert(!ld_psn_devices(NULL, &trace, collect, lookup));
    assert(!ld_psn_devices("", &trace, collect, lookup));
    assert(!ld_psn_devices("invalid\r\n", &trace, collect, lookup));
    char oversized[16386];
    memset(oversized, 'x', sizeof(oversized) - 1);
    oversized[sizeof(oversized) - 1] = 0;
    assert(!ld_psn_devices(oversized, &trace, collect, lookup));
    assert(!ld_psn_devices(synthetic, &trace, NULL, lookup));
    assert(!ld_psn_prepare(synthetic, test_mac, (uint8_t[6]){3}, account, account, choice, 20000, callbacks, lookup));
    assert(!ld_psn_prepare(synthetic, test_mac, test_mac, account, (uint8_t[8]){2}, choice, 20000, callbacks, lookup));
    assert(!ld_psn_prepare(synthetic, test_mac, test_mac, account, account, (uint8_t[32]){0}, 20000, callbacks, lookup));
    assert(!ld_psn_prepare(synthetic, test_mac, test_mac, account, account, choice, 7999, callbacks, lookup));
    assert(!ld_psn_prepare(synthetic, test_mac, test_mac, account, account, choice, 40001, callbacks, lookup));
    assert(!ld_psn_prepare(synthetic, test_mac, test_mac, account, account, choice, 20000, (LDCallbacks){0}, lookup));
    assert(!ld_psn_devices(synthetic, &trace, collect, (LDPSNLookup){0}));
    trace.cancelled = true;
    assert(!prepare() && !trace.lookups);
    trace.cancelled = false;
    trace.cancel_during_lookup = true;
    assert(!ld_psn_devices(synthetic, &trace, collect, lookup));
    assert(trace.lookups == 1 && !trace.choices);
    trace.cancelled = trace.cancel_during_lookup = false;
    for (trace.list = Enabled; trace.list <= Error; ++trace.list) {
        if (trace.list != Missing) {
            trace.choices = 0;
            assert(ld_psn_devices(synthetic, &trace, collect, lookup) == (trace.list <= Disabled));
            assert(trace.choices == (trace.list == Enabled ? 2 : trace.list == Disabled ? 1 : 0));
        }
        if (trace.list != Enabled) assert(!prepare());
    }
    trace.list = Enabled;
    LDSession *session = prepare();
    assert(session);
    assert(!ld_stop(session, true)); // prepared without starting must not stop/join a nonexistent worker
    assert(!trace.stops && !trace.joins && !trace.rests);

    LDSession local = {.cb = callbacks};
    atomic_init(&local.phase, Connecting);
    ChiakiEvent failure = {.type = CHIAKI_EVENT_QUIT, .quit.reason = CHIAKI_QUIT_REASON_STREAM_CONNECTION_UNKNOWN};
    event_received(&failure, &local);
    assert(trace.status == 2); // ordinary LAN retries stay enabled
}

static bool permission(void *ctx, bool final) {
    assert(ctx == &trace && trace.next == (final ? Request : Create));
    assert(++trace.gates == (final ? 2 : 1));
    if (final && trace.gate == CancelOnRecheck) ld_psn_cancel(trace.owner);
    return trace.gate != (final ? DenyOnRecheck : DenyInitially);
}

static ChiakiErrorCode step(ChiakiHolepunchSession handle, enum Step which) {
    assert(handle == trace.owner->stream.holepunch_session && trace.next++ == which);
    if (which == trace.interrupt_at) {
        dispatch_semaphore_signal(trace.blocked);
        wait_for(trace.released); // late success after cancellation
    }
    return which == trace.fail_at ? CHIAKI_ERR_HOST_DOWN : CHIAKI_ERR_SUCCESS;
}
ChiakiErrorCode test_create(ChiakiHolepunchSession handle) { return step(handle, Create); }
ChiakiErrorCode test_offer(ChiakiHolepunchSession handle) { return step(handle, Offer); }
ChiakiErrorCode test_request(ChiakiHolepunchSession handle, const uint8_t *uid, ChiakiHolepunchConsoleType type) {
    assert(type == CHIAKI_HOLEPUNCH_CONSOLE_TYPE_PS5 && !memcmp(uid, choice, sizeof(choice)));
    return step(handle, Request);
}
ChiakiErrorCode test_control(ChiakiHolepunchSession handle, ChiakiHolepunchPortType port) {
    assert(port == CHIAKI_HOLEPUNCH_PORT_TYPE_CTRL);
    return step(handle, Control);
}
static void *wait_for_stop(void *ctx) {
    assert(ctx == &trace);
    wait_for(trace.finish);
    return NULL;
}
ChiakiErrorCode test_start(ChiakiSession *stream) {
    assert(stream == &trace.owner->stream);
    assert(!memcmp(stream->ld_psn_expected_mac, test_mac, sizeof(test_mac)));
    assert(!memcmp(stream->connect_info.psn_account_id, account, sizeof(account)));
    assert(stream->connect_info.video_profile.bitrate == 20000);
    assert(stream->connect_info.video_profile.codec == CHIAKI_CODEC_H265_HDR);
    assert(!stream->ld_remote && !stream->ld_dial && !stream->auto_regist);
    ChiakiErrorCode result = step(stream->holepunch_session, Start);
    if (result == CHIAKI_ERR_SUCCESS) assert(!pthread_create(&trace.worker, NULL, wait_for_stop, &trace));
    if (trace.interrupt_at == Start) {
        // The worker's callback can run before the start function returns.
        // A late Connected must not publish a session or authorize rest.
        ChiakiEvent late = {.type = CHIAKI_EVENT_CONNECTED};
        stream->event_cb(&late, stream->event_cb_user);
        assert(!trace.status);
    }
    return result;
}
ChiakiErrorCode test_stop(ChiakiSession *stream) {
    assert(stream == &trace.owner->stream && ++trace.stops == 1 && !trace.joins);
    dispatch_semaphore_signal(trace.finish);
    return CHIAKI_ERR_SUCCESS;
}
ChiakiErrorCode test_join(ChiakiSession *stream) {
    assert(stream == &trace.owner->stream && trace.stops && ++trace.joins == 1);
    assert(!pthread_join(trace.worker, NULL));
    return CHIAKI_ERR_SUCCESS;
}
ChiakiErrorCode test_rest(ChiakiSession *stream) {
    assert(stream == &trace.owner->stream && ++trace.rests == 1 && !trace.stops);
    return CHIAKI_ERR_SUCCESS;
}
void test_interrupt(ChiakiHolepunchSession handle, bool stop_thread) {
    assert(handle == trace.owner->stream.holepunch_session && stop_thread && ++trace.interrupts == 1);
    dispatch_semaphore_signal(trace.released);
}

static void *cancel_setup(void *ctx) {
    wait_for(trace.blocked);
    ld_psn_cancel(ctx);
    ld_psn_cancel(ctx);
    return NULL;
}

static void run(enum Step failure, enum Step cancel, enum Gate gate, bool quit, bool wrong) {
    memset(&trace, 0, sizeof(trace));
    trace.gate = gate;
    trace.fail_at = failure;
    trace.interrupt_at = cancel;
    trace.blocked = dispatch_semaphore_create(0);
    trace.released = dispatch_semaphore_create(0);
    trace.finish = dispatch_semaphore_create(0);
    trace.owner = prepare();
    assert(trace.owner && trace.lookups == 1);
    pthread_t interrupt;
    if (cancel != Complete) assert(!pthread_create(&interrupt, NULL, cancel_setup, trace.owner));
    bool requested = false;
    bool started = ld_psn_start(trace.owner, &trace, permission, &requested);
    if (cancel != Complete) assert(!pthread_join(interrupt, NULL));
    assert(started == (failure == Complete && cancel == Complete && gate == Allow));
    assert(requested == (trace.next > Request));
    if (failure != Complete) assert(trace.next == failure + 1);
    if (cancel != Complete) assert(trace.next == cancel + 1);
    if (gate != Allow) assert(trace.next == (gate == DenyInitially ? Create : Request));
    assert(trace.interrupts == (cancel != Complete || gate == CancelOnRecheck));
    bool again = false;
    assert(!ld_psn_start(trace.owner, &trace, permission, &again) && again == requested);
    ld_psn_cancel(trace.owner); // off-queue cancellation after return does nothing
    if (wrong) {
        assert(started && !quit);
        trace.owner->stream.ld_psn_rejected_console = true;
        ChiakiEvent lost = {.type = CHIAKI_EVENT_QUIT, .quit.reason = CHIAKI_QUIT_REASON_PSN_REGIST_FAILED};
        event_received(&lost, trace.owner);
        assert(trace.status == 7);
    } else if (started) {
        ChiakiEvent connected = {.type = CHIAKI_EVENT_CONNECTED};
        event_received(&connected, trace.owner);
        assert(trace.status == 1);
        if (!quit) {
            ChiakiEvent lost = {.type = CHIAKI_EVENT_QUIT, .quit.reason = CHIAKI_QUIT_REASON_STREAM_CONNECTION_UNKNOWN};
            event_received(&lost, trace.owner);
            assert(trace.status == 3); // no automatic PSN retry
        }
    }
    assert(ld_stop(trace.owner, true) == wrong);
    assert(trace.stops == (started || cancel == Start) && trace.joins == trace.stops);
    assert(trace.rests == (started && quit));
    dispatch_release(trace.finish);
    dispatch_release(trace.released);
    dispatch_release(trace.blocked);
}

int main(void) {
    alarm(12);
    identity();
    trace.owner = prepare();
    assert(trace.owner);
    ld_psn_cancel(trace.owner);
    bool requested = true;
    assert(!ld_psn_start(trace.owner, &trace, permission, &requested) && !requested && !trace.gates);
    ld_stop(trace.owner, false);
    for (enum Step step = Create; step < Complete; ++step) {
        run(step, Complete, Allow, false, false);
        run(Complete, step, Allow, false, false);
    }
    for (enum Gate gate = Allow; gate <= CancelOnRecheck; ++gate) run(Complete, Complete, gate, false, false);
    run(Complete, Complete, Allow, true, false);
    run(Complete, Complete, Allow, false, true);
    alarm(0);
    puts("Offline PSN bridge passed device selection, two wake checks, cancellation, start and join.");
}
