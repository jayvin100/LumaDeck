// Feed a synthetic sequence directly through the linked libchiaki receiver.
// The byte in each unit identifies its place in this test, never real audio.
#include <chiaki/audioreceiver.h>
#include <chiaki/session.h>
#include <assert.h>
#include <stdio.h>
#include <stdlib.h>

typedef struct {
    unsigned count;
    int units[32];
} Trace;

static void delivered(uint8_t *bytes, size_t size, void *user)
{
    Trace *trace = user;
    assert(trace->count < 32 && size <= 1);
    trace->units[trace->count++] = bytes && size == 1 ? bytes[0] : -1;
}

static void packet(ChiakiAudioReceiver *receiver, uint16_t index, unsigned sources,
                   unsigned copies, uint8_t *bytes, bool haptics)
{
    ChiakiTakionAVPacket packet = {
        .codec = 5, .frame_index = index, .is_haptics = haptics,
        .units_in_frame_total = sources + copies,
        .units_in_frame_fec = (uint16_t)(0x100 | (copies << 4) | sources),
        .data = bytes, .data_size = sources + copies
    };
    chiaki_audio_receiver_av_packet(receiver, &packet);
}

static void exercise(uint16_t first, unsigned missing, unsigned copies)
{
    ChiakiSession session = {0};
    Trace trace = {0};
    session.audio_sink = (ChiakiAudioSink){.user = &trace, .frame_cb = delivered};
    ChiakiAudioReceiver receiver = {0};
    assert(chiaki_audio_receiver_init(&receiver, &session, NULL) == CHIAKI_ERR_SUCCESS);
    packet(&receiver, first, 3, 0, (uint8_t[]){1, 2, 3}, false);
    assert(trace.count == 3);
    unsigned base = 4 + missing;
    uint8_t data[6] = {base, base + 1};
    for (unsigned i = 0; i < copies; ++i) data[2+i] = base - copies + i;
    packet(&receiver, (uint16_t)(first + base - 1), 2, copies, data, false);
    // A repeated packet may never play twice.
    packet(&receiver, (uint16_t)(first + base - 1), 2, copies, data, false);
    assert(trace.count == base + 1);
    for (unsigned n = 1; n <= trace.count; ++n) {
        int expected = (n >= 4 && n < base - copies) ? -1 : (int)n;
        if (trace.units[n - 1] != expected) {
            fprintf(stderr, "Gap %u, copies %u, position %u: expected %d, got %d (-1 means concealment)\n",
                    missing, copies, n, expected, trace.units[n - 1]);
            exit(1);
        }
    }
    chiaki_audio_receiver_fini(&receiver);
}

// One independent unit per packet separates the initial three-unit gate
// from steady-state queue depth. Check both sides of sequence rollover.
static void steady_start(uint16_t first)
{
    ChiakiSession session = {0};
    Trace trace = {0};
    session.audio_sink = (ChiakiAudioSink){.user = &trace, .frame_cb = delivered};
    ChiakiAudioReceiver receiver = {0};
    assert(chiaki_audio_receiver_init(&receiver, &session, NULL) == CHIAKI_ERR_SUCCESS);
    for (unsigned n = 1; n <= 12; ++n) {
        packet(&receiver, (uint16_t)(first + n - 1), 1, 0, (uint8_t[]){n}, false);
        assert(trace.count == (n < 3 ? 0 : n));
        assert(receiver.jitter_buffer_count == (n < 3 ? n : 0));
    }
    for (unsigned n = 0; n < trace.count; ++n)
        assert(trace.units[n] == (int)n + 1);
    chiaki_audio_receiver_fini(&receiver);
}

static void reordered_start(void)
{
    ChiakiSession session = {0};
    Trace trace = {0};
    session.audio_sink = (ChiakiAudioSink){.user = &trace, .frame_cb = delivered};
    ChiakiAudioReceiver receiver = {0};
    assert(chiaki_audio_receiver_init(&receiver, &session, NULL) == CHIAKI_ERR_SUCCESS);
    packet(&receiver, 4, 1, 1, (uint8_t[]){4, 3}, false);
    packet(&receiver, 2, 1, 1, (uint8_t[]){2, 1}, false);
    assert(trace.count == 4);
    for (unsigned n = 0; n < trace.count; n++) assert(trace.units[n] == (int)n + 1);
    chiaki_audio_receiver_fini(&receiver);
}

int main(void)
{
    steady_start(1);
    steady_start(65534);
    reordered_start();
    for (unsigned gap = 0; gap < 4; ++gap)
        for (unsigned copies = 0; copies < 4; ++copies) {
            exercise(1, gap, copies);
            exercise(65533, gap, copies);
        }
    ChiakiSession session = {0};
    Trace trace = {0};
    session.haptics_sink = (ChiakiAudioSink){.user = &trace, .frame_cb = delivered};
    ChiakiAudioReceiver receiver = {0};
    assert(chiaki_audio_receiver_init(&receiver, &session, NULL) == CHIAKI_ERR_SUCCESS);
    packet(&receiver, 6, 2, 2, (uint8_t[]){6, 7, 4, 5}, true);
    assert(trace.count == 2 && trace.units[0] == 6 && trace.units[1] == 7);
    chiaki_audio_receiver_fini(&receiver);
    puts("Verified 32 audio histories, startup drain, reordered startup and unchanged haptics order.");
    return 0;
}
