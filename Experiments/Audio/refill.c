// Diagnostic only. Split one hardware pull at the end of the recovery
// interval to model resuming mid-buffer. No device, real clock or app.
#include "CAudio.h"
#include <stdlib.h>
#include <stdio.h>

enum { packet = 480, rate = 48000 };
typedef struct {
    unsigned padding, late;
    uint64_t gaps, drops;
} Result;

static void check(int condition)
{
    if (!condition) {
        fputs("Audio recovery accounting failed\n", stderr);
        exit(EXIT_FAILURE);
    }
}

static Result run(unsigned slice, unsigned batch, unsigned spread, unsigned seed, unsigned reserve)
{
    LDAudio *ring = ld_audio_create(rate, 2);
    check(ring != NULL);
    int16_t pcm[packet * 2] = {0}, out[1024];
    unsigned next = 0, sent = 0, refill = 0;
    Result r = {0};
    for (unsigned tick = 0; tick < 12 * rate; tick += slice) {
        // Deliver batches in order, even when jitter exceeds one interval.
        while (next <= tick) {
            for (unsigned i = 0; i < batch; i++)
                check(ld_audio_push(ring, pcm, packet) == packet);
            seed = seed * 1664525u + 1013904223u;
            unsigned delay = (seed >> 8) % (spread + 1);
            next = ++sent * batch * packet + delay;
        }
        unsigned prefix = 0;
        if (reserve && refill && refill < slice &&
            ld_audio_queued(ring) >= slice + packet &&
            ld_audio_queued(ring) >= slice - refill + reserve * packet) {
            prefix = refill;
            check(ld_audio_pull(ring, out, prefix) == 0);
        }
        unsigned count = ld_audio_pull(ring, out + prefix * 2, slice - prefix);
        unsigned missing = slice - count;
        refill = refill > slice ? refill - slice : 0;
        if (ld_audio_underruns(ring) != r.gaps) {
            check(!prefix);
            r.gaps = ld_audio_underruns(ring);
            if (missing < packet) refill = packet - missing;
        }
        r.padding += missing;
        if (tick >= rate) r.late += missing;
    }
    r.drops = ld_audio_dropped(ring);
    check(ld_audio_padding(ring) == r.padding);
    check(ld_audio_rendered(ring) + r.padding == 12 * rate);
    ld_audio_destroy(ring);
    return r;
}

int main(void)
{
    // Fourteen packets consumed over thirteen pulls leave 64 frames.
    // Replenish before the next callback and measure the full padded gap.
    LDAudio *ring = ld_audio_create(rate, 2);
    check(ring != NULL);
    int16_t pcm[packet * 2] = {0}, out[1024];
    for (int i = 0; i < 13; i++) {
        unsigned packets = i == 0 ? 3 : (i < 12 ? 1 : 0);
        for (unsigned j = 0; j < packets; j++)
            check(ld_audio_push(ring, pcm, packet) == packet);
        check(ld_audio_mix(ring, out, 512));
    }
    check(ld_audio_queued(ring) == 64 && ld_audio_padding(ring) == 0);
    check(ld_audio_mix(ring, out, 512));
    for (unsigned i = 0; i < 3; i++)
        check(ld_audio_push(ring, pcm, packet) == packet);
    (void)ld_audio_mix(ring, out, 512);
    printf("512-frame pull, replenished with 1440 frames, padded %llu, remaining %u\n",
           ld_audio_padding(ring), ld_audio_queued(ring));
    ld_audio_destroy(ring);

    for (unsigned reserve = 0; reserve <= 3; reserve++) {
        unsigned n = 0, worse = 0, better = 0, lateWorse = 0, lateBetter = 0;
        uint64_t gaps = 0, drops = 0, padding = 0, late = 0;
        for (unsigned slice = 128; slice <= 512; slice *= 2)
        for (unsigned batch = 1; batch <= 3; batch++)
        for (unsigned spread = 0; spread <= 672; spread += 112)
        for (unsigned seed = 1; seed <= 24; seed++) {
            Result base = run(slice, batch, spread, seed, 0);
            Result test = reserve ? run(slice, batch, spread, seed, reserve) : base;
            n++;
            gaps += test.gaps;
            padding += test.padding;
            late += test.late;
            drops += test.drops;
            worse += test.gaps > base.gaps;
            better += test.gaps < base.gaps;
            lateWorse += test.late > base.late;
            lateBetter += test.late < base.late;
        }
        printf("reserve %u cases %u gaps %llu padding %llu late %llu drops %llu "
               "more_gaps %u fewer_gaps %u more_late %u less_late %u\n",
               reserve, n, gaps, padding, late, drops, worse, better, lateWorse, lateBetter);
    }
    return 0;
}
