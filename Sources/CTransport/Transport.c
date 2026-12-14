// All libchiaki objects stay behind this ABI. Calls for a session run on
// the app's worker except for the explicit PSN setup interrupt. Callbacks
// borrow their arguments only for the duration of the call. Never
// synchronously reenter a session from a libchiaki media callback.
#define __STDC_WANT_LIB_EXT1__ 1
#include "CTransport.h"
#include "libaway.h"

#include <arpa/inet.h>
#include <dispatch/dispatch.h>
#include <ifaddrs.h>
#include <net/if.h>
#include <pthread.h>
#include <pthread/qos.h>
#include <stdatomic.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#include <chiaki/discovery.h>
#include <chiaki/ld_timing.h>
#include <chiaki/opusdecoder.h>
#include <chiaki/session.h>
#include <chiaki/thread.h>
#include "PSNConnection.h"

static pthread_once_t initialization = PTHREAD_ONCE_INIT;
static bool initialized;
static ChiakiLog silent;

// Registered once before creating any session. The hook runs on the new
// pthread itself. Leave discovery, management and other workers at default QoS.
static void prioritize_playback(ChiakiThreadName name, void *unused) {
    (void)unused;
    if (name == CHIAKI_THREAD_NAME_TAKION || name == CHIAKI_THREAD_NAME_FEEDBACK)
        (void)pthread_set_qos_class_self_np(QOS_CLASS_USER_INTERACTIVE, 0);
}

static void initialize(void) {
    chiaki_log_init(&silent, 0, NULL, NULL);
    chiaki_log_init(&psn_log, CHIAKI_LOG_ERROR | CHIAKI_LOG_WARNING | CHIAKI_LOG_INFO, psn_log_line, NULL);
    initialized = chiaki_lib_init() == CHIAKI_ERR_SUCCESS;
    if (initialized) chiaki_thread_set_affinity_cb(prioritize_playback, NULL);
}

static bool ready(void) {
    return pthread_once(&initialization, initialize) == 0 && initialized;
}

static void wipe(void *bytes, size_t count) {
    (void)memset_s(bytes, count, 0, count);
}

// No DNS, numeric aliases, broadcast addresses on home /24s, or public hosts.
bool ld_valid_host(const char *host) {
    struct in_addr addr;
    char canonical[INET_ADDRSTRLEN];
    if (!host || inet_pton(AF_INET, host, &addr) != 1 ||
        !inet_ntop(AF_INET, &addr, canonical, sizeof(canonical)) || strcmp(canonical, host))
        return false;
    uint32_t ip = ntohl(addr.s_addr);
    if ((ip & 255) == 0 || (ip & 255) == 255) return false;
    return (ip >> 24) == 10 || (ip >> 20) == 0xac1 || (ip >> 16) == 0xc0a8;
}

static bool tunnel_interface(const struct ifaddrs *it) {
    return (it->ifa_flags & IFF_POINTOPOINT) || !strncmp(it->ifa_name, "utun", 4) || !strncmp(it->ifa_name, "ipsec", 5);
}

// Ask the kernel which source it would use for this specific destination.
// A UDP connect selects the route without sending a datagram. An unrelated
// active VPN should never reduce the bitrate for a directly reachable PS5.
LDRoute ld_route(const char *host) {
    LDRoute route = {0};
    struct sockaddr_in peer = { .sin_family = AF_INET, .sin_len = sizeof(peer),
                                .sin_port = htons(CHIAKI_DISCOVERY_PORT_PS5) };
    if (!ld_valid_host(host) || inet_pton(AF_INET, host, &peer.sin_addr) != 1) return route;
    int fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP);
    if (fd < 0) return route;
    struct sockaddr_in source = {0};
    socklen_t len = sizeof(source);
    bool selected = connect(fd, (struct sockaddr *)&peer, sizeof(peer)) == 0 &&
                    getsockname(fd, (struct sockaddr *)&source, &len) == 0;
    close(fd);
    if (!selected || source.sin_addr.s_addr == peer.sin_addr.s_addr) return route;
    struct ifaddrs *interfaces = NULL;
    if (getifaddrs(&interfaces)) return route;
    for (struct ifaddrs *it = interfaces; it; it = it->ifa_next) {
        if (!it->ifa_addr || it->ifa_addr->sa_family != AF_INET || !(it->ifa_flags & IFF_UP) ||
            (it->ifa_flags & IFF_LOOPBACK) ||
            ((struct sockaddr_in *)it->ifa_addr)->sin_addr.s_addr != source.sin_addr.s_addr) continue;
        uint32_t index = if_nametoindex(it->ifa_name);
        if (route.index && route.index != index) { route = (LDRoute){0}; break; }
        route.index = index;
        route.tunnel = tunnel_interface(it);
        uint32_t mask = it->ifa_netmask ? ((struct sockaddr_in *)it->ifa_netmask)->sin_addr.s_addr : 0;
        route.direct = !route.tunnel && mask && !((source.sin_addr.s_addr ^ peer.sin_addr.s_addr) & mask);
    }
    freeifaddrs(interfaces);
    return route;
}

// A system VPN can claim the console's home address with a more specific
// route, even while the Mac is on that network. Name the physical interface
// whose subnet holds the host when the kernel would use anything else.
// Sends nothing. Its sockets must be bound to the interface.
LDRoute ld_route_link(const char *host) {
    LDRoute route = {0};
    struct in_addr peer;
    if (!ld_valid_host(host) || inet_pton(AF_INET, host, &peer) != 1 || ld_route(host).direct) return route;
    struct ifaddrs *interfaces = NULL;
    if (getifaddrs(&interfaces)) return route;
    for (struct ifaddrs *it = interfaces; it && !route.index; it = it->ifa_next) {
        if (!it->ifa_addr || it->ifa_addr->sa_family != AF_INET || !it->ifa_netmask ||
            !(it->ifa_flags & IFF_UP) || (it->ifa_flags & IFF_LOOPBACK) || tunnel_interface(it)) continue;
        uint32_t own = ((struct sockaddr_in *)it->ifa_addr)->sin_addr.s_addr;
        uint32_t mask = ((struct sockaddr_in *)it->ifa_netmask)->sin_addr.s_addr;
        if (!mask || own == peer.s_addr || ((own ^ peer.s_addr) & mask)) continue;
        route.index = if_nametoindex(it->ifa_name);
        route.direct = route.index != 0;
    }
    freeifaddrs(interfaces);
    return route;
}

static bool same_route(LDRoute a, LDRoute b) {
    return a.index == b.index && a.tunnel == b.tunnel && a.direct == b.direct;
}

static bool link_routed(const char *host, LDRoute expected) {
    return expected.index && !expected.away && same_route(ld_route_link(host), expected);
}

static bool still_routed(const char *host, LDRoute expected) {
    if (expected.away) return !expected.index && expected.tunnel;
    if (!expected.index) return false;
    return same_route(ld_route(host), expected) || link_routed(host, expected);
}

int ld_away_validate(const uint8_t *file, size_t size, const char *host) {
    return ld_valid_host(host) ? (int)ldwg_open((uint8_t *)file, size, (char *)host, 1) : 0;
}

LDRoute ld_away_open(const uint8_t *file, size_t size, const char *host) {
    if (!ld_valid_host(host)) return (LDRoute){0};
    uintptr_t handle = ldwg_open((uint8_t *)file, size, (char *)host, 0);
    return (LDRoute){ .tunnel = handle != 0, .away = handle };
}

int ld_router_validate(const uint8_t *file, size_t size) {
    return (int)ldwg_open((uint8_t *)file, size, NULL, 1);
}

LDRoute ld_router_open(const uint8_t *file, size_t size) {
    return (LDRoute){ .away = ldwg_open((uint8_t *)file, size, NULL, 0) };
}

int ld_away_step(LDRoute route) {
    return route.away ? ldwg_step(route.away) : -1;
}

void ld_away_close(LDRoute route) {
    if (route.away) ldwg_close(route.away);
}

static int hex_value(uint8_t c) {
    if (c >= '0' && c <= '9') return c - '0';
    if (c >= 'a' && c <= 'f') return c - 'a' + 10;
    if (c >= 'A' && c <= 'F') return c - 'A' + 10;
    return -1;
}

int ld_host_state(const char *hostID, const uint8_t *mac6, bool standby) {
    if (!hostID || !mac6 || strlen(hostID) != 12) return -1;
    for (int i = 0; i < 6; ++i) {
        int hi = hex_value(hostID[2*i]), lo = hex_value(hostID[2*i+1]);
        if (hi < 0 || lo < 0 || (hi * 16 + lo) != mac6[i]) return -1;
    }
    return standby ? 2 : 1;
}

static bool registration_value(const uint8_t *reg16, uint64_t *value) {
    if (!reg16 || !reg16[0]) return false;
    uint64_t parsed = 0;
    size_t length = 0;
    while (length < 16 && reg16[length]) {
        int digit = hex_value(reg16[length]);
        if (length >= 8 || digit < 0) return false;
        parsed = parsed * 16 + (unsigned)digit;
        ++length;
    }
    for (; length < 16; ++length)
        if (reg16[length]) return false;
    if (value) *value = parsed;
    return true;
}

typedef struct {
    dispatch_semaphore_t done;
    uint8_t mac[6], reg[16], key[16];
    bool success;
} Pairing;

static void paired(ChiakiRegistEvent *event, void *context) {
    Pairing *p = context;
    if (event->type == CHIAKI_REGIST_EVENT_TYPE_FINISHED_SUCCESS && event->registered_host) {
        const ChiakiRegisteredHost *host = event->registered_host;
        memcpy(p->mac, host->server_mac, sizeof(p->mac));
        memcpy(p->reg, host->rp_regist_key, sizeof(p->reg));
        memcpy(p->key, host->rp_key, sizeof(p->key));
        p->success = host->target == CHIAKI_TARGET_PS5_1 && registration_value(p->reg, NULL);
    }
    dispatch_semaphore_signal(p->done);
}

bool ld_pair(const char *host, const uint8_t *account8, uint32_t pin,
             uint8_t *mac6, uint8_t *reg16, uint8_t *key16, void *context, bool (*cancelled)(void *)) {
    if (!ld_valid_host(host) || !account8 || pin > 99999999 ||
        !mac6 || !reg16 || !key16 || !ready()) return false;
    Pairing p = { .done = dispatch_semaphore_create(0) };
    if (!p.done) return false;
    ChiakiRegist reg = {0};
    ChiakiRegistInfo info = { .host = host, .target = CHIAKI_TARGET_PS5_1, .pin = pin };
    memcpy(info.psn_account_id, account8, sizeof(info.psn_account_id));
    bool success = false;
    if ((!cancelled || !cancelled(context)) && chiaki_regist_start(&reg, &silent, &info, paired, &p) == CHIAKI_ERR_SUCCESS) {
        long timeout = 1;
        for (int tick = 0; tick < 120 && timeout; ++tick) {
            if (cancelled && cancelled(context)) break;
            timeout = dispatch_semaphore_wait(p.done, dispatch_time(DISPATCH_TIME_NOW, 100 * NSEC_PER_MSEC));
        }
        if (timeout) chiaki_regist_stop(&reg);
        chiaki_regist_fini(&reg); // joins before any callback data is released
        if (!timeout && p.success) {
            memcpy(mac6, p.mac, sizeof(p.mac));
            memcpy(reg16, p.reg, sizeof(p.reg));
            memcpy(key16, p.key, sizeof(p.key));
            success = true;
        }
    }
    dispatch_release(p.done);
    wipe(&p, sizeof(p));
    wipe(&reg, sizeof(reg));
    wipe(&info, sizeof(info));
    return success;
}

typedef struct {
    dispatch_semaphore_t done;
    const char *address;
    const uint8_t *mac;
    int result;
} Probe;

static void discovered(ChiakiDiscoveryHost *host, void *context) {
    Probe *p = context;
    if (p->result || !host->host_addr || strcmp(p->address, host->host_addr)) return;
    if (!chiaki_discovery_host_is_ps5(host))
        p->result = -1;
    else if (host->state == CHIAKI_DISCOVERY_HOST_STATE_READY ||
             host->state == CHIAKI_DISCOVERY_HOST_STATE_STANDBY)
        p->result = ld_host_state(host->host_id, p->mac, host->state == CHIAKI_DISCOVERY_HOST_STATE_STANDBY);
    if (p->result) dispatch_semaphore_signal(p->done);
}

static bool open_discovery(ChiakiDiscovery *discovery, LDRoute route) {
    if (!route.index) return false;
    if (chiaki_discovery_init(discovery, &silent, AF_INET) != CHIAKI_ERR_SUCCESS) return false;
    const int disabled = 0;
    if (setsockopt(discovery->socket, SOL_SOCKET, SO_BROADCAST, &disabled, sizeof(disabled)) ||
        setsockopt(discovery->socket, IPPROTO_IP, IP_BOUND_IF, &route.index, sizeof(route.index))) {
        chiaki_discovery_fini(discovery);
        return false;
    }
    return true;
}

// The pinned lib exports its response parser without a header declaration.
extern ChiakiErrorCode chiaki_discovery_srch_response_parse(ChiakiDiscoveryHost *, struct sockaddr *,
    char *, size_t, char *, size_t);

static int remote_discovery(LDRoute route, ChiakiDiscoveryPacket *packet, const char *host, const uint8_t *mac) {
    char request[512], response[2048], address[INET_ADDRSTRLEN];
    int length = chiaki_discovery_packet_fmt(request, sizeof(request), packet);
    if (length <= 0 || length >= (int)sizeof(request)) return 0;
    int count = ldwg_discover(route.away, request, length + 1, mac ? response : NULL, mac ? sizeof(response)-1 : 0);
    wipe(request, sizeof(request));
    if (!mac) return count == 0;
    if (count <= 0 || count >= (int)sizeof(response)) return 0;
    // The connected in-tunnel UDP socket accepts only the paired destination.
    struct sockaddr_in peer = { .sin_family = AF_INET, .sin_len = sizeof(peer) };
    if (inet_pton(AF_INET, host, &peer.sin_addr) != 1) return 0;
    ChiakiDiscoveryHost reply;
    response[count] = 0;
    if (chiaki_discovery_srch_response_parse(&reply, (struct sockaddr *)&peer, address,
        sizeof(address), response, count) != CHIAKI_ERR_SUCCESS) return 0;
    if (!chiaki_discovery_host_is_ps5(&reply)) return -1;
    if (reply.state != CHIAKI_DISCOVERY_HOST_STATE_READY && reply.state != CHIAKI_DISCOVERY_HOST_STATE_STANDBY) return 0;
    return ld_host_state(reply.host_id, mac, reply.state == CHIAKI_DISCOVERY_HOST_STATE_STANDBY);
}

int ld_probe(const char *host, const uint8_t *mac6, LDRoute route) {
    if (!ld_valid_host(host) || !mac6 || !ready()) return 0;
    struct sockaddr_in target = { .sin_family = AF_INET, .sin_len = sizeof(target),
                                  .sin_port = htons(CHIAKI_DISCOVERY_PORT_PS5) };
    if (inet_pton(AF_INET, host, &target.sin_addr) != 1) return 0;
    ChiakiDiscoveryPacket packet = { .cmd = CHIAKI_DISCOVERY_CMD_SRCH,
                                     .protocol_version = CHIAKI_DISCOVERY_PROTOCOL_VERSION_PS5 };
    if (route.away) return remote_discovery(route, &packet, host, mac6);
    ChiakiDiscovery discovery;
    if (!open_discovery(&discovery, route)) return 0;
    Probe probe = { .done = dispatch_semaphore_create(0), .address = host, .mac = mac6 };
    ChiakiDiscoveryThread thread;
    if (probe.done && chiaki_discovery_thread_start(&thread, &discovery, discovered, &probe) == CHIAKI_ERR_SUCCESS) {
        if (chiaki_discovery_send(&discovery, &packet, (struct sockaddr *)&target, sizeof(target)) == CHIAKI_ERR_SUCCESS)
            dispatch_semaphore_wait(probe.done, dispatch_time(DISPATCH_TIME_NOW, 650 * NSEC_PER_MSEC));
        chiaki_discovery_thread_stop(&thread); // joins before reading result
    }
    if (probe.done) dispatch_release(probe.done);
    chiaki_discovery_fini(&discovery);
    return probe.result;
}

bool ld_wake(const char *host, const uint8_t *reg16, LDRoute route) {
    uint64_t value;
    if (!ld_valid_host(host) || !registration_value(reg16, &value) || !ready()) return false;
    if (route.away) {
        ChiakiDiscoveryPacket packet = { .cmd = CHIAKI_DISCOVERY_CMD_WAKEUP,
            .protocol_version = CHIAKI_DISCOVERY_PROTOCOL_VERSION_PS5, .user_credential = value };
        return remote_discovery(route, &packet, host, NULL);
    }
    ChiakiDiscovery discovery;
    if (!still_routed(host, route) || !open_discovery(&discovery, route)) return false;
    ChiakiErrorCode result = chiaki_discovery_wakeup(&silent, &discovery, host, value, true);
    chiaki_discovery_fini(&discovery);
    return result == CHIAKI_ERR_SUCCESS;
}

enum Phase { Connecting, AwaitingPIN, Connected, Ended };
struct LDSession {
    ChiakiSession stream;
    ChiakiOpusDecoder opus;
    ChiakiAudioSink opus_sink;
    bool produced_pcm; // only the serialized Opus decoder callbacks
    LDCallbacks cb;
    atomic_int phase;
    PSNSetup psn;
};

static bool retryable(ChiakiQuitReason reason) {
    switch (reason) {
        case CHIAKI_QUIT_REASON_SESSION_REQUEST_UNKNOWN:
        case CHIAKI_QUIT_REASON_SESSION_REQUEST_CONNECTION_REFUSED:
        case CHIAKI_QUIT_REASON_CTRL_UNKNOWN:
        case CHIAKI_QUIT_REASON_CTRL_CONNECT_FAILED:
        case CHIAKI_QUIT_REASON_CTRL_CONNECTION_REFUSED:
        case CHIAKI_QUIT_REASON_STREAM_CONNECTION_UNKNOWN:
            return true;
        default:
            // Do not attempt to take over an occupied session or countermand
            // a remote shutdown/disconnect.
            return false;
    }
}

static void event_received(ChiakiEvent *event, void *context) {
    LDSession *s = context;
    int expected = Connecting;
    int status;
    switch (event->type) {
        case CHIAKI_EVENT_CONNECTED:
            if (!atomic_compare_exchange_strong(&s->phase, &expected, Connected)) return;
            atomic_store(&psn_log_open, false);
            status = 1;
            break;
        case CHIAKI_EVENT_QUIT:
            if (atomic_exchange(&s->phase, Ended) == Ended) return;
            // A new PSN connection can wake the console. Require an explicit
            // Connect after a remote quit, even for a transient error.
            if (s->stream.holepunch_session) psn_step("session", (int)event->quit.reason);
            if (s->stream.ld_psn_rejected_console) status = 7;
            else status = !s->stream.holepunch_session && retryable(event->quit.reason) ? 2 : 3;
            break;
        case CHIAKI_EVENT_LOGIN_PIN_REQUEST:
            if (!atomic_compare_exchange_strong(&s->phase, &expected, AwaitingPIN)) return;
            status = 4;
            break;
        case CHIAKI_EVENT_VIDEO_FEC_FAILURE:
            // This event can arrive without a subsequent video sample. It
            // counts a failed repair, independent of later lost-frame totals.
            if (s->cb.videoFECFailure && atomic_load(&s->phase) == Connected)
                s->cb.videoFECFailure(s->cb.context);
            return;
        case CHIAKI_EVENT_RUMBLE:
            if (s->cb.rumble && atomic_load(&s->phase) == Connected)
                s->cb.rumble(s->cb.context, event->rumble.left, event->rumble.right);
            return;
        case CHIAKI_EVENT_TRIGGER_INTENSITY:
        case CHIAKI_EVENT_TRIGGER_EFFECTS: {
            if (!s->cb.triggers || atomic_load(&s->phase) != Connected) return;
            // The pinned stream connection processes pad info and effects on
            // the same Takion callback thread. Its default is Strong. Apple
            // has no global attenuation API, so reduced settings release both.
            LDTriggerEffects pair = { .left.mode = 0x05, .right.mode = 0x05 };
            if (event->type == CHIAKI_EVENT_TRIGGER_INTENSITY) {
                if (event->intensity == Strong) return;
            } else if (s->stream.stream_connection.trigger_intensity == Strong) {
                const ChiakiTriggerEffectsEvent *effects = &event->trigger_effects;
                pair.left.mode = effects->type_left;
                pair.right.mode = effects->type_right;
                memcpy(pair.left.parameters, effects->left, sizeof(pair.left.parameters));
                memcpy(pair.right.parameters, effects->right, sizeof(pair.right.parameters));
            }
            s->cb.triggers(s->cb.context, pair);
            return;
        }
        default:
            return;
    }
    s->cb.event(s->cb.context, status);
}

// The pinned control implementation invokes this sink unconditionally.
static void display_restriction(void *context, bool restricted) {
    LDSession *s = context;
    if (atomic_load(&s->phase) != Ended)
        s->cb.event(s->cb.context, restricted ? 5 : 6);
}

static bool video_received(uint8_t *bytes, size_t count, int32_t lost, bool recovered, void *context) {
    LDSession *s = context;
    // The parameter sets may arrive before CHIAKI_EVENT_CONNECTED.
    LDFrameObservation o = ld_take_observation(&ld_receive_clock);
    LDVideoTiming timing = {
        .queueUS = o.queue_us, .assemblyUS = o.assembly_us, .expiries = o.expiries,
        .skipped = o.skipped, .target = o.target, .rtt = o.rtt, .loss = o.loss,
        .delivered = o.delivered, .matched = o.matched, .repaired = o.repaired,
        .noParity = o.no_parity, .hasTarget = o.has_target, .hasRTT = o.has_rtt, .hasLoss = o.has_loss
    };
    return atomic_load(&s->phase) == Ended || s->cb.video(s->cb.context, bytes, count, lost, recovered, timing);
}

static void audio_format(uint32_t channels, uint32_t rate, void *context) {
    LDSession *s = context;
    if (s->cb.audioFormat && atomic_load(&s->phase) != Ended)
        s->cb.audioFormat(s->cb.context, rate, channels);
}

static void audio_received(int16_t *pcm, size_t frames, void *context) {
    LDSession *s = context;
    s->produced_pcm = true;
    if (s->cb.audio && atomic_load(&s->phase) != Ended)
        s->cb.audio(s->cb.context, pcm, frames);
}

// libchiaki's receiver requests Opus packet-loss concealment by passing
// a zero-length unit. The synchronous decoder may still emit a full PCM
// block. Ring counters alone cannot distinguish that from received sound.
static void encoded_header(ChiakiAudioHeader *header, void *context) {
    LDSession *s = context;
    s->opus_sink.header_cb(header, s->opus_sink.user);
}

static void encoded_frame(uint8_t *data, size_t size, void *context) {
    LDSession *s = context;
    s->produced_pcm = false;
    s->opus_sink.frame_cb(data, size, s->opus_sink.user);
    if ((!size || !s->produced_pcm) && s->cb.audioIssue && atomic_load(&s->phase) != Ended)
        s->cb.audioIssue(s->cb.context, size == 0, !s->produced_pcm);
}

static void destroy(LDSession *s) {
    chiaki_session_fini(&s->stream);
    chiaki_opus_decoder_fini(&s->opus);
    wipe(s, sizeof(*s));
    free(s);
}

static ChiakiConnectInfo playback_profile(uint32_t kbps) {
    return (ChiakiConnectInfo){
        .ps5 = true, .enable_dualsense = true,
        .enable_idr_on_fec_failure = true, .packet_loss_max = 1.0,
        .video_profile = { .width = 1920, .height = 1080, .max_fps = 60,
                           .bitrate = kbps, .codec = CHIAKI_CODEC_H265_HDR }
    };
}

// Consume the connection info. The pinned session initializer also owns
// any supplied rendezvous handle on failure. No network worker starts here.
static LDSession *prepare_playback(ChiakiConnectInfo *info, uintptr_t away, LDCallbacks callbacks) {
    LDSession *s = calloc(1, sizeof(*s));
    if (!s) {
        if (info->holepunch_session) chiaki_holepunch_session_fini(info->holepunch_session);
        wipe(info, sizeof(*info));
        return NULL;
    }
    s->cb = callbacks;
    atomic_init(&s->phase, Connecting);
    atomic_init(&s->psn.state, PSNReady);
    ChiakiErrorCode err = chiaki_session_init(&s->stream, info, &silent);
    wipe(info, sizeof(*info));
    if (err != CHIAKI_ERR_SUCCESS) {
        wipe(s, sizeof(*s));
        free(s);
        return NULL;
    }

    ChiakiCtrlDisplaySink display = { .user = s, .cantdisplay_cb = display_restriction };
    chiaki_session_ctrl_set_display_sink(&s->stream, &display);
    ChiakiAudioSink sink = { .user = s, .header_cb = encoded_header, .frame_cb = encoded_frame };
    if (away) {
        s->stream.ld_remote = away;
        s->stream.ld_dial = ldwg_dial;
    }
    chiaki_opus_decoder_init(&s->opus, &silent);
    chiaki_opus_decoder_set_cb(&s->opus, audio_format, audio_received, s);
    chiaki_opus_decoder_get_sink(&s->opus, &s->opus_sink);
    chiaki_session_set_audio_sink(&s->stream, &sink);
    chiaki_session_set_event_cb(&s->stream, event_received, s);
    chiaki_session_set_video_sample_cb(&s->stream, video_received, s);
    return s;
}

bool ld_psn_device_id(char *buffer, size_t capacity) {
    if (!buffer || !capacity) return false;
    buffer[0] = 0;
    if (capacity < CHIAKI_DUID_STR_SIZE || !ready()) return false;
    char value[CHIAKI_DUID_STR_SIZE] = {0};
    size_t size = sizeof(value);
    // The pinned generator adds the characters written to its starting
    // size. Check the actual terminated string instead of trusting that sum.
    bool ok = chiaki_holepunch_generate_client_device_uid(value, &size) == CHIAKI_ERR_SUCCESS &&
              !value[sizeof(value) - 1] && strspn(value, "0123456789abcdefABCDEF") == sizeof(value) - 1;
    if (ok) memcpy(buffer, value, sizeof(value));
    wipe(value, sizeof(value));
    return ok;
}

bool ld_psn_devices(const char *grant, void *context, LDPSNDevice device, LDPSNLookup lookup) {
    if (!device || !lookup.cancelled || lookup.cancelled(lookup.context) ||
        !psn_valid_grant(grant) || !ready()) return false;
    ChiakiHolepunchDeviceInfo *list = NULL;
    size_t count = 0;
    ChiakiErrorCode status = chiaki_ld_list_devices(grant, CHIAKI_HOLEPUNCH_CONSOLE_TYPE_PS5,
                                                    &list, &count, &psn_log, lookup.context, lookup.cancelled);
    if (status != CHIAKI_ERR_SUCCESS) psn_step("console list", (int)status);
    bool valid = status == CHIAKI_ERR_SUCCESS && !lookup.cancelled(lookup.context) && psn_valid_list(list, count);
    if (valid) {
        for (size_t i = 0; i < count; ++i) {
            if (!list[i].remoteplay_enabled) continue;
            // libchiaki's fixed-width name may be missing its final NUL.
            char name[sizeof(list[i].device_name) + 1] = {0};
            memcpy(name, list[i].device_name, sizeof(list[i].device_name));
            device(context, list[i].device_uid, name);
            wipe(name, sizeof(name));
        }
    }
    if (list) {
        if (status == CHIAKI_ERR_SUCCESS && count <= PSNDeviceLimit) wipe(list, count * sizeof(*list));
        chiaki_holepunch_free_device_list(&list);
    }
    return valid;
}

typedef struct { const uint8_t *uid; bool found; } PSNSelection;

static void psn_select(void *context, const uint8_t *uid, const char *name) {
    (void)name;
    PSNSelection *selection = context;
    if (!memcmp(selection->uid, uid, 32)) selection->found = true;
}

LDSession *ld_psn_prepare(const char *grant, const uint8_t *currentMAC6, const uint8_t *boundMAC6,
                          const uint8_t *account8, const uint8_t *boundAccount8, const uint8_t *boundUID32,
                          uint32_t kbps, LDCallbacks callbacks, LDPSNLookup lookup) {
    psn_log_begin();
    if (!callbacks.event || !callbacks.video || kbps < 8000 || kbps > 40000 ||
        !psn_matches_pair(currentMAC6, boundMAC6, account8, boundAccount8, boundUID32)) {
        psn_step("link check", 0);
        return NULL;
    }
    PSNSelection selection = { .uid = boundUID32 };
    if (!ld_psn_devices(grant, &selection, psn_select, lookup) || !selection.found) {
        psn_step(selection.found ? "console list" : "linked console lookup", 0);
        return NULL;
    }
    ChiakiConnectInfo info = playback_profile(kbps);
    info.holepunch_session = chiaki_holepunch_session_init(grant, &psn_log);
    if (!info.holepunch_session) { psn_step("session allocation", 0); return NULL; }
    memcpy(info.psn_account_id, account8, sizeof(info.psn_account_id));
    LDSession *s = prepare_playback(&info, 0, callbacks);
    if (!s) psn_step("playback setup", 0);
    if (s) {
        memcpy(s->stream.ld_psn_expected_mac, currentMAC6, sizeof(s->stream.ld_psn_expected_mac));
        memcpy(s->psn.uid, boundUID32, sizeof(s->psn.uid));
    }
    return s;
}

int ld_psn_check(const char *grant, int *network) {
    if (network) *network = -1;
    psn_log_begin();
    if (!psn_valid_grant(grant) || !ready()) { psn_step("check input", 0); return -1; }
    ChiakiHolepunchSession handle = chiaki_holepunch_session_init(grant, &psn_log);
    if (!handle) { psn_step("session allocation", 0); return -1; }
    psn_guess_ports(handle);
    ChiakiErrorCode err = chiaki_holepunch_session_create(handle);
    if (err != CHIAKI_ERR_SUCCESS) psn_step("session create", (int)err);
    else {
        psn_note("LumaDeck: check passed, PSN session created");
        // The same local step as a connection: public address lookups and a
        // local socket. The offer is never posted, so nobody receives it.
        ChiakiErrorCode offer = holepunch_session_create_offer(handle);
        if (offer == CHIAKI_ERR_SUCCESS) psn_note("LumaDeck: check passed, offer prepared");
        else psn_step("offer", (int)offer);
        if (network) *network = (int)offer;
    }
    // Removes the empty PSN session and joins the notification worker.
    chiaki_holepunch_session_fini(handle);
    return (int)err;
}

size_t ld_psn_report(char *buffer, size_t capacity) {
    if (!buffer || !capacity) return 0;
    pthread_mutex_lock(&psn_log_lock);
    size_t count = psn_log_used < capacity - 1 ? psn_log_used : capacity - 1;
    memcpy(buffer, psn_log_text, count);
    buffer[count] = 0;
    pthread_mutex_unlock(&psn_log_lock);
    return count;
}

bool ld_psn_start(LDSession *s, void *context, LDPSNGate mayRequest, bool *consoleRequested) {
    if (!consoleRequested) return false;
    *consoleRequested = false;
    if (!s || !s->stream.holepunch_session) return false;
    *consoleRequested = s->psn.requested;
    int expected = PSNReady;
    if (!atomic_compare_exchange_strong(&s->psn.state, &expected, PSNPreparing)) return false;
    bool started = psn_connect(&s->psn, &s->stream, context, mayRequest);
    *consoleRequested = s->psn.requested;
    return atomic_exchange(&s->psn.state, PSNFinished) != PSNCancelled && started;
}

void ld_psn_cancel(LDSession *s) {
    if (!s || !s->stream.holepunch_session) return;
    int state = atomic_load(&s->psn.state);
    do {
        if (state == PSNCancelled || state == PSNFinished) return;
    } while (!atomic_compare_exchange_weak(&s->psn.state, &state, PSNCancelled));
    // A worker created concurrently can emit Connected before start returns.
    // Retire its callbacks and any permission to request rest immediately.
    atomic_store(&s->phase, Ended);
    if (state != PSNReady)
        chiaki_holepunch_main_thread_cancel(s->stream.holepunch_session, true);
}

LDSession *ld_start(const char *host, const uint8_t *reg16, const uint8_t *key16, LDRoute route, uint32_t kbps, LDCallbacks callbacks) {
    if (!ld_valid_host(host) || !registration_value(reg16, NULL) || !key16 ||
        !callbacks.event || !callbacks.video || kbps < 8000 || kbps > 40000 ||
        !still_routed(host, route) || !ready()) return NULL;
    ChiakiConnectInfo info = playback_profile(kbps);
    info.host = host;
    memcpy(info.regist_key, reg16, sizeof(info.regist_key));
    memcpy(info.morning, key16, sizeof(info.morning));
    LDSession *s = prepare_playback(&info, route.away, callbacks);
    if (!s) return NULL;
    if (link_routed(host, route)) s->stream.ld_bound_if = route.index;
    if (chiaki_session_start(&s->stream) != CHIAKI_ERR_SUCCESS) {
        destroy(s);
        return NULL;
    }
    return s;
}

void ld_input(LDSession *s, const LDInput *in) {
    if (!s || !in || atomic_load(&s->phase) != Connected) return;
    ChiakiControllerState state;
    chiaki_controller_state_set_idle(&state);
    state.buttons = in->buttons;
    state.l2_state = in->l2;
    state.r2_state = in->r2;
    state.left_x = in->lx;
    state.left_y = in->ly;
    state.right_x = in->rx;
    state.right_y = in->ry;
    state.touches[0] = (ChiakiControllerTouch){ .x = in->x0, .y = in->y0, .id = in->touch0 };
    state.touches[1] = (ChiakiControllerTouch){ .x = in->x1, .y = in->y1, .id = in->touch1 };
    state.gyro_x = in->gyroX;
    state.gyro_y = in->gyroY;
    state.gyro_z = in->gyroZ;
    state.accel_x = in->accelX;
    state.accel_y = in->accelY;
    state.accel_z = in->accelZ;
    state.orient_x = in->qx;
    state.orient_y = in->qy;
    state.orient_z = in->qz;
    state.orient_w = in->qw;
    chiaki_session_set_controller_state(&s->stream, &state);
}

void ld_login(LDSession *s, const char *pin) {
    if (!s || !pin || strlen(pin) != 4 || strspn(pin, "0123456789") != 4) return;
    int expected = AwaitingPIN;
    if (atomic_compare_exchange_strong(&s->phase, &expected, Connecting))
        chiaki_session_set_login_pin(&s->stream, (const uint8_t *)pin, 4);
}

bool ld_stop(LDSession *s, bool requestRest) {
    if (!s) return false;
    int previous = atomic_exchange(&s->phase, Ended);
    if (s->stream.holepunch_session && !s->psn.worker_started) {
        destroy(s);
        return false;
    }
    // A pending private TCP dial can hold a libchiaki mutex. Interrupt only
    // connection establishment. Existing control and media pumps outlive join.
    if (s->stream.ld_remote) ldwg_cancel_dials(s->stream.ld_remote);
    // Upstream ctrl drains queued messages before processing a normal stop.
    if (requestRest && previous == Connected) chiaki_session_goto_bed(&s->stream);
    chiaki_session_stop(&s->stream);
    chiaki_session_join(&s->stream);
    bool rejected = s->stream.ld_psn_rejected_console;
    destroy(s);
    return rejected;
}
