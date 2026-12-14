// Exercise the same private profile builder, sinks and destructor as ld_start,
// without exposing libchiaki types to Swift or adding a diagnostic launch mode.
// This translation unit is never linked into the app.
#include "../../Sources/CTransport/Transport.c"
#include <assert.h>
#include <stdio.h>
#if __has_feature(address_sanitizer)
#include <sanitizer/asan_interface.h>
#endif

typedef struct {
    int connected, video, audio, format, rumble;
} Capture;

static void status(void *context, int value) {
    assert(value == 1);
    ((Capture *)context)->connected++;
}
static bool video(void *context, const uint8_t *bytes, size_t count, int32_t lost,
                  bool recovered, LDVideoTiming timing) {
    assert(count == 1 && bytes[0] == 42 && !lost && !recovered && !timing.delivered);
    ((Capture *)context)->video++;
    return true;
}
static void format(void *context, uint32_t rate, uint32_t channels) {
    assert(rate == 48000 && channels == 2);
    ((Capture *)context)->format++;
}
static void audio(void *context, const int16_t *pcm, size_t frames) {
    assert(pcm && frames == 480);
    ((Capture *)context)->audio++;
}
static void rumble(void *context, uint8_t left, uint8_t right) {
    assert(left == 11 && right == 22);
    ((Capture *)context)->rumble++;
}

// Only local allocation and initialization. An empty string is intentional.
// No PSN requests, device enumeration, session creation, offer or worker start.
static void check(bool remote, uint32_t kbps) {
    Capture out = {0};
    LDCallbacks callbacks = { .context = &out, .event = status, .video = video,
        .audioFormat = format, .audio = audio, .rumble = rumble };
    ChiakiConnectInfo info = playback_profile(kbps);
    uint8_t synthetic[CHIAKI_PSN_ACCOUNT_ID_SIZE];
    memset(synthetic, 0x55, sizeof(synthetic));
    if (remote) {
        info.holepunch_session = chiaki_holepunch_session_init("", &silent);
        assert(info.holepunch_session);
        memcpy(info.psn_account_id, synthetic, sizeof(synthetic));
    } else {
        info.host = "127.0.0.1"; // numeric loopback for the local initializer
    }
    LDSession *s = prepare_playback(&info, 0, callbacks);
    assert(s && !info.holepunch_session && !info.ps5);
    ChiakiSession *stream = &s->stream;
    assert(!!stream->holepunch_session == remote);
    assert(!!stream->connect_info.host_addrinfos == !remote);
    if (remote) assert(!memcmp(stream->connect_info.psn_account_id, synthetic, sizeof(synthetic)));
    assert(!stream->ld_remote && !stream->ld_dial && !stream->rudp && !stream->auto_regist);
    const ChiakiConnectVideoProfile *p = &stream->connect_info.video_profile;
    assert(p->width == 1920 && p->height == 1080 && p->max_fps == 60 &&
           p->bitrate == kbps && p->codec == CHIAKI_CODEC_H265_HDR);
    assert(stream->connect_info.enable_dualsense && stream->connect_info.enable_idr_on_fec_failure);
    assert(!stream->connect_info.video_profile_auto_downgrade);

    // Inject synthetic callback events only. No real media or hardware output.
    ChiakiEvent event = { .type = CHIAKI_EVENT_CONNECTED };
    stream->event_cb(&event, stream->event_cb_user);
    event.type = CHIAKI_EVENT_RUMBLE;
    event.rumble.left = 11;
    event.rumble.right = 22;
    stream->event_cb(&event, stream->event_cb_user);
    uint8_t marker = 42;
    assert(stream->video_sample_cb(&marker, 1, 0, false, stream->video_sample_cb_user));
    ChiakiAudioHeader header;
    chiaki_audio_header_set(&header, 2, 16, 48000, 480);
    stream->audio_sink.header_cb(&header, stream->audio_sink.user);
    // Ask the actual Opus decoder for one concealed frame.
    stream->audio_sink.frame_cb(NULL, 0, stream->audio_sink.user);
    assert(out.connected == 1 && out.video == 1 && out.format == 1 && out.audio == 1 && out.rumble == 1);
#if __has_feature(address_sanitizer)
    uintptr_t allocation = (uintptr_t)stream->holepunch_session;
    if (remote) assert(!__asan_address_is_poisoned((void *)allocation));
#endif
    destroy(s); // No worker started, so no join is due.
#if __has_feature(address_sanitizer)
    if (remote) assert(__asan_address_is_poisoned((void *)allocation));
#endif
}

// The private setup log keeps its first and latest lines, whole.
static void check_log(void) {
    psn_log_begin();
    char line[48];
    for (int i = 0; i < 2000; ++i) {
        snprintf(line, sizeof(line), "line %04d padded to a fixed forty-one chars", i);
        psn_note(line);
    }
    static char text[sizeof(psn_log_text) + 1];
    size_t count = ld_psn_report(text, sizeof(text));
    size_t width = strlen(line) + 1;
    assert(count > 3 * PSNLogHead && count <= sizeof(psn_log_text) && count % width == 0);
    assert(!strncmp(text, "line 0000 ", 10) && !strncmp(text + count - width, "line 1999 ", 10));
    for (size_t at = 0; at < count; at += width)
        assert(!strncmp(text + at, "line ", 5) && text[at + width - 1] == '\n');
    atomic_store(&psn_log_open, false);
    psn_note("ignored after close");
    assert(ld_psn_report(text, sizeof(text)) == count);
}

// A launched app starts with 256 descriptors. Probing needs more, and select
// needs every descriptor to stay below FD_SETSIZE.
static void check_descriptors(void) {
    struct rlimit limit;
    assert(!getrlimit(RLIMIT_NOFILE, &limit));
    if (limit.rlim_max < FD_SETSIZE) return;
    limit.rlim_cur = 256;
    assert(!setrlimit(RLIMIT_NOFILE, &limit));
    psn_allow_probes();
    assert(!getrlimit(RLIMIT_NOFILE, &limit) && limit.rlim_cur == FD_SETSIZE);
    psn_allow_probes();
    assert(!getrlimit(RLIMIT_NOFILE, &limit) && limit.rlim_cur == FD_SETSIZE);
}

int main(void) {
    assert(ready());
    check_log();
    check_descriptors();
    for (int i = 0; i < 8; ++i) {
        check(false, 40000);
        check(true, 40000);
        check(true, 20000);
        check(true, 12000);
    }
    puts("32 offline playback initializations passed. No PSN connection or PS5 session started.");
}
