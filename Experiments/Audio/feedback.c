// Synthetic congestion accounting only. Exercise the linked receiver without
// connecting a transport or sending feedback. The socket check never binds.
#include <chiaki/audioreceiver.h>
#include <chiaki/session.h>
#include <assert.h>
#include <stdio.h>
#include <pthread.h>
#include <stdatomic.h>
#include <sys/socket.h>
#include <unistd.h>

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

static void send_units(ChiakiAudioReceiver *receiver, uint16_t index, unsigned sources, unsigned copies)
{
    uint8_t data[30] = {1, 2};
    assert(sources + copies && sources < 16 && copies < 16);
    ChiakiTakionAVPacket packet = {
        .codec = 5, .frame_index = index, .units_in_frame_total = sources + copies,
        .units_in_frame_fec = (uint16_t)(0x100 | (copies << 4) | sources),
        .data = data, .data_size = sources + copies
    };
    chiaki_audio_receiver_av_packet(receiver, &packet);
}

static void emit(ChiakiAudioReceiver *receiver, Window *w, uint16_t index, unsigned sources)
{
    send_units(receiver, index, sources, 0);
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
    assert(received == unique && lost == missing);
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

static void expect(ChiakiPacketStats *stats, bool reset, uint64_t expected, uint64_t gaps)
{
    uint64_t received, lost;
    chiaki_packet_stats_get(stats, reset, &received, &lost);
    assert(received == expected && lost == gaps);
}

static void report_boundaries(void)
{
    ChiakiPacketStats stats;
    assert(chiaki_packet_stats_init(&stats) == CHIAKI_ERR_SUCCESS);
    ChiakiSession session = {0};
    ChiakiAudioReceiver receiver = {0};
    assert(chiaki_audio_receiver_init(&receiver, &session, &stats) == CHIAKI_ERR_SUCCESS);

    // Arbitrary startup, out-of-order wrap and redundancy. No phantom prefix.
    expect(&stats, true, 0, 0);
    send_units(&receiver, 0, 2, 0);
    send_units(&receiver, 65532, 2, 0);
    expect(&stats, false, 2, 1);
    send_units(&receiver, 65534, 2, 1);
    send_units(&receiver, 65534, 2, 1);
    send_units(&receiver, 2, 0, 2);
    expect(&stats, true, 3, 0);
    expect(&stats, true, 0, 0);

    // The last report ended at start zero. Do not recount it or a prior start.
    send_units(&receiver, 0, 2, 0);
    send_units(&receiver, 65534, 2, 0);
    send_units(&receiver, 6, 2, 2);
    expect(&stats, false, 1, 2);
    send_units(&receiver, 4, 2, 0);
    expect(&stats, true, 2, 1);
    send_units(&receiver, 2, 2, 0); // already declared lost
    send_units(&receiver, 8, 2, 0);
    expect(&stats, true, 1, 0);
    send_units(&receiver, 10, 3, 0);
    send_units(&receiver, 13, 1, 0);
    send_units(&receiver, 14, 2, 0);
    send_units(&receiver, 19, 2, 0);
    chiaki_packet_stats_push_generation(&stats, 800, 3);
    expect(&stats, true, 804, 3); // mixed grouping, only video loss is certain
    send_units(&receiver, 24, 2, 0);
    expect(&stats, true, 1, 0); // width two, step five has no unique interpretation
    send_units(&receiver, 28, 2, 0);
    expect(&stats, true, 1, 1); // consistent again
    chiaki_audio_receiver_fini(&receiver);

    // Exactly half a sequence is ambiguous. A forward displacement of 64 is
    // valid and must not try to shift a uint64_t by its width.
    chiaki_packet_stats_push_audio(&stats, 28 + 32768, 2);
    expect(&stats, true, 0, 0);
    chiaki_packet_stats_push_audio(&stats, 92, 2);
    chiaki_packet_stats_push_audio(&stats, 30, 2);
    chiaki_packet_stats_push_audio(&stats, 30, 2);
    expect(&stats, true, 2, 30);
    chiaki_packet_stats_fini(&stats);

    assert(chiaki_packet_stats_init(&stats) == CHIAKI_ERR_SUCCESS);
    assert(chiaki_audio_receiver_init(&receiver, &session, &stats) == CHIAKI_ERR_SUCCESS);
    // A repeated start can carry a previously missing source. There is
    // no unambiguous gap between starts 40 and 42 in this grouping.
    send_units(&receiver, 40, 1, 0);
    send_units(&receiver, 40, 2, 0);
    send_units(&receiver, 42, 1, 0);
    expect(&stats, true, 2, 0);
    send_units(&receiver, 44, 1, 0);
    send_units(&receiver, 42, 2, 0); // a closed report cannot mask a new gap
    expect(&stats, true, 1, 1);
    chiaki_audio_receiver_fini(&receiver);
    chiaki_packet_stats_fini(&stats);

    assert(chiaki_packet_stats_init(&stats) == CHIAKI_ERR_SUCCESS);
    for (unsigned i = 0; i < 131072; ++i)
        chiaki_packet_stats_push_seq(&stats, (uint16_t)(40000 + i));
    expect(&stats, true, 131072, 0);
    chiaki_packet_stats_fini(&stats);
    puts("Verified startup, grouping, FEC, wrap, reordering, stale packets and report boundaries.");
}

enum { bursts = 100000 };
typedef struct {
    ChiakiPacketStats stats;
    atomic_bool done;
} Stress;

static void *feed(void *context)
{
    Stress *run = context;
    for (unsigned i = 0; i < bursts; ++i) {
        uint16_t start = (uint16_t)(65530 + i * 2);
        chiaki_packet_stats_push_audio(&run->stats, start, 2);
        chiaki_packet_stats_push_audio(&run->stats, start, 2);
        chiaki_packet_stats_push_generation(&run->stats, 10, 1);
    }
    atomic_store(&run->done, true);
    return NULL;
}

static void concurrent_resets(void)
{
    Stress run = {0};
    assert(chiaki_packet_stats_init(&run.stats) == CHIAKI_ERR_SUCCESS);
    pthread_t producer;
    assert(pthread_create(&producer, NULL, feed, &run) == 0);
    uint64_t received = 0, lost = 0;
    for (;;) {
        bool done = atomic_load(&run.done);
        uint64_t rx, gaps;
        chiaki_packet_stats_get(&run.stats, true, &rx, &gaps);
        received += rx;
        lost += gaps;
        if (done) break;
    }
    assert(pthread_join(producer, NULL) == 0);
    assert(received == 11 * bursts && lost == bursts);
    expect(&run.stats, true, 0, 0);
    chiaki_packet_stats_fini(&run.stats);
    puts("Verified concurrent snapshot/reset totals over 100,000 duplicated audio starts and video groups.");
}

// Force denial or a bad readback without relying on the host's socket limits.
enum { minimum = 0x19000, target = 2 * 1024 * 1024 };
static struct {
    int size, writes;
    bool deny, bad_readback;
} simulated;

static int read_buffer(int fd, int level, int option, void *value, socklen_t *size)
{
    if (fd >= 0) return getsockopt(fd, level, option, value, size);
    assert(level == SOL_SOCKET && option == SO_RCVBUF && *size == sizeof(int));
    if (simulated.bad_readback && simulated.writes) return -1;
    *(int *)value = simulated.size;
    return 0;
}

static int write_buffer(int fd, int level, int option, const void *value, socklen_t size)
{
    if (fd >= 0) return setsockopt(fd, level, option, value, size);
    assert(level == SOL_SOCKET && option == SO_RCVBUF && size == sizeof(int));
    ++simulated.writes;
    int requested = *(const int *)value;
    if (requested == target && simulated.deny) return -1;
    simulated.size = requested;
    return 0;
}

#define getsockopt read_buffer
#define setsockopt write_buffer
#include "takion_rcvbuf.h"
#undef getsockopt
#undef setsockopt

static void receive_buffer(void)
{
    simulated.size = minimum / 2;
    simulated.deny = true;
    assert(takion_set_receive_buffer(-1, minimum) == 0);
    assert(simulated.writes == 2 && simulated.size == minimum);
    simulated.size = minimum * 2;
    assert(takion_set_receive_buffer(-1, minimum) == 0);
    assert(simulated.writes == 3 && simulated.size == minimum * 2);
    simulated.deny = false;
    simulated.bad_readback = true;
    simulated.writes = 0;
    assert(takion_set_receive_buffer(-1, minimum) == 0);
    assert(simulated.writes == 2 && simulated.size == minimum * 2);
    simulated.size = target * 2;
    simulated.bad_readback = false;
    assert(takion_set_receive_buffer(-1, minimum) == 0);
    assert(simulated.writes == 2 && simulated.size == target * 2);

    int fd = socket(AF_INET, SOCK_DGRAM, 0);
    assert(fd >= 0);
    int before, after;
    socklen_t len = sizeof(int);
    assert(getsockopt(fd, SOL_SOCKET, SO_RCVBUF, &before, &len) == 0);
    assert(takion_set_receive_buffer(fd, minimum) == 0);
    assert(getsockopt(fd, SOL_SOCKET, SO_RCVBUF, &after, &len) == 0);
    assert(after >= minimum && after >= before);
    assert(close(fd) == 0);
    printf("Verified receive-buffer fallback and unbound UDP socket readback %d -> %d bytes.\n", before, after);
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
    printf("Linked statistics match all %u fixed-width histories.\n", histories);
    report_boundaries();
    concurrent_resets();
    receive_buffer();
    return 0;
}
