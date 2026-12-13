// Synthetic congestion accounting only. Exercise the linked receiver without
// creating a transport or sending feedback. The alternative stays in this lab.
#include <chiaki/audioreceiver.h>
#include <chiaki/session.h>
#include <assert.h>
#include <stdio.h>

#ifdef NDEBUG
#error This offline check requires assertions
#endif

typedef struct {
    uint16_t first;
    unsigned width;
    uint64_t seen;
    unsigned extent;
} Window;

// Probe only for a known, stable number of source units per datagram.
// Index from the next expected frame at the preceding report boundary.
// Reordering can fill a hole once. Copies for error correction do not advance it.
static bool observe(Window *w, uint16_t index, unsigned sources)
{
    if (!sources || w->width != sources) return false;
    unsigned offset = (uint16_t)(index - w->first);
    if (offset == 0x8000) return false;
    if (offset > 0x8000) return true; // already closed window
    if (offset % sources || offset / sources >= 64) return false;
    unsigned slot = offset / sources;
    w->seen |= UINT64_C(1) << slot;
    if (slot + 1 > w->extent) w->extent = slot + 1;
    return true;
}

static void delivered(uint8_t *bytes, size_t size, void *context)
{
    if (bytes && size) ++*(unsigned *)context;
}

static void emit(ChiakiAudioReceiver *receiver, Window *w, uint16_t index, unsigned sources)
{
    uint8_t data[2] = {1, 2};
    assert(sources && sources <= sizeof(data));
    ChiakiTakionAVPacket packet = {
        .codec = 5, .frame_index = index, .units_in_frame_total = sources,
        .units_in_frame_fec = (uint16_t)(0x100 | sources),
        .data = data, .data_size = sources
    };
    chiaki_audio_receiver_av_packet(receiver, &packet);
    if (w) assert(observe(w, index, sources));
}

static void check(unsigned first, unsigned width, unsigned omit, unsigned repeat, const char *label)
{
    ChiakiPacketStats stats;
    assert(chiaki_packet_stats_init(&stats) == CHIAKI_ERR_SUCCESS);
    unsigned played = 0;
    ChiakiSession session = {0};
    session.audio_sink = (ChiakiAudioSink){.user = &played, .frame_cb = delivered};
    ChiakiAudioReceiver receiver = {0};
    assert(chiaki_audio_receiver_init(&receiver, &session, &stats) == CHIAKI_ERR_SUCCESS);
    for (unsigned i = 1; i < first; i += width) emit(&receiver, NULL, (uint16_t)i, width);
    chiaki_packet_stats_reset(&stats);
    played = 0;
    Window observed = {.first = (uint16_t)first, .width = width};
    unsigned packets = 20 / width;
    // The last packet must arrive so any missing packet is observable.
    assert(omit < packets && repeat <= packets && (!omit || omit != repeat));
    for (unsigned n = 1; n <= packets; n++) {
        uint16_t index = (uint16_t)(first + width * (n - 1));
        if (n != omit) emit(&receiver, &observed, index, width);
        if (n == repeat) emit(&receiver, &observed, index, width);
    }

    uint64_t received, lost;
    chiaki_packet_stats_get(&stats, false, &received, &lost);
    unsigned unique = (unsigned)__builtin_popcountll(observed.seen);
    unsigned missing = observed.extent - unique;
    assert(unique == packets - (omit != 0) && missing == (omit != 0));
    if (label) {
        printf("%s: audio units delivered %u, linked received/lost %llu/%llu, "
               "16-bit lost %u, lab received/lost %u/%u\n", label, played,
               (unsigned long long)received, (unsigned long long)lost,
               (unsigned)(uint16_t)lost, unique, missing);
        if (!omit) assert(played == 20);

        // The real estimator combines audio and video before applying the
        // loss reporting cap. This video count is a control, not a live rate.
        if (width == 1 && repeat && !omit) {
            chiaki_packet_stats_push_generation(&stats, 800, 0);
            uint64_t rx, gaps;
            chiaki_packet_stats_get(&stats, true, &rx, &gaps);
            assert(rx == received + 800 && gaps == lost);
            printf("With 800 received video packets and zero video loss: %.3f%% combined estimate\n",
                   100.0 * (double)gaps / (double)(rx + gaps));
            chiaki_packet_stats_get(&stats, false, &rx, &gaps);
            assert(rx == 0 && gaps == 0);
        }
    }
    chiaki_audio_receiver_fini(&receiver);
    chiaki_packet_stats_fini(&stats);
}

int main(void)
{
    check(21, 1, 0, 0, "Steady");
    check(21, 1, 0, 4, "Duplicate");
    check(21, 1, 4, 0, "Gap");
    check(21, 1, 4, 8, "Gap and duplicate");
    check(21, 2, 0, 0, "Two source units per packet");
    check(65530, 1, 0, 0, "Wrap");
    unsigned histories = 0;
    for (unsigned width = 1; width <= 2; ++width)
        for (unsigned omit = 0; omit < 20 / width; ++omit)
            for (unsigned repeat = 0; repeat <= 20 / width; ++repeat) {
                if (omit && repeat == omit) continue;
                check(21, width, omit, repeat, NULL);
                ++histories;
            }
    Window w = {.first = 65534, .width = 2};
    assert(observe(&w, 0, 2) && observe(&w, 65532, 2) && observe(&w, 65534, 2));
    assert(observe(&w, 0, 2) && w.seen == 3 && w.extent == 2);
    assert(!observe(&w, 2, 1) && !observe(&w, 3, 2) && !observe(&w, 126, 2));
    assert(!observe(&w, 32766, 2) && observe(&w, 124, 2) && w.extent == 64);
    printf("Verified fixed-width lab counts over %u histories plus reordering and bounds.\n", histories);
    return 0;
}
