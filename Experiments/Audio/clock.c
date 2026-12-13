// Offline only. Exercise the actual 48 kHz ring with a virtual packet clock.
// No output device, app launch, live packets, or changes to playback policy.
#include "CAudio.h"
#include <assert.h>
#include <stdio.h>

enum { rate = 48000, packet = rate / 100, seconds = 600 };
typedef enum { unchanged, fixed, learned, sustained, policies } Policy;
typedef struct {
    int direction, previous;
    unsigned elapsed, sum, count, target;
} Controller;

// The original Swift experiment uses a 456–800 frame deadband. Grouped
// packets can sit above it even with matched clocks. Instead learn the
// depth from the first uninterrupted window and correct slow departures.
// Relearn after discontinuities. Neither method changes startup prefill.
static void measure(Controller *c, Policy policy, unsigned slice, unsigned depth)
{
    c->elapsed += slice;
    c->sum += depth;
    c->count++;
    unsigned horizon = policy == fixed ? rate : policy == sustained ? 8 * rate : 4 * rate;
    if (c->count * slice < horizon) return;
    if (policy == fixed) {
        c->direction = c->sum < 456 * c->count ? -1 : c->sum > 800 * c->count;
    } else if (policy == learned) {
        unsigned mean = c->sum / c->count;
        if (!c->target) c->target = mean;
        c->direction = mean + 64 < c->target ? -1 : mean > c->target + 64;
    } else if (policy == sustained) {
        // Require two consecutive eight-second windows on the same side
        // of the original depth by more than 4 ms. A single noisy window
        // cannot start correction. Stop as soon as the signal disappears.
        unsigned mean = c->sum / c->count;
        if (!c->target) c->target = mean;
        int sign = mean + 192 < c->target ? -1 : mean > c->target + 192;
        c->direction = sign == c->previous ? sign : 0;
        c->previous = sign;
    }
    c->sum = c->count = 0;
}

// Same one-frame adjustment as AudioTests. Never mix left into right.
// Interpolate only a corrected slice and keep both endpoints exact.
static void interpolate(const int16_t *pcm, unsigned source, int16_t *out, unsigned frames)
{
    int span = (int)frames - 1;
    for (unsigned i = 0; i < frames; ++i) {
        int pos = (int)(i * (source - 1));
        int a = pos / span, b = a + (a + 1 < (int)source);
        int fraction = pos % span;
        for (int ch = 0; ch < 2; ++ch)
            out[2*i + ch] = (int16_t)((pcm[2*a + ch] * (span - fraction)
                                        + pcm[2*b + ch] * fraction) / span);
    }
    assert(out[0] == pcm[0] && out[1] == pcm[1]);
    assert(out[2*frames - 2] == pcm[2*source - 2] && out[2*frames - 1] == pcm[2*source - 1]);
    for (unsigned i = 0; i < frames; ++i) assert(out[2*i] == -out[2*i+1]);
}

typedef struct {
    uint64_t gaps, dropped, padding, corrections;
    unsigned peak;
    int net;
} Result;

static Result run(Policy policy, int ppm, unsigned slice, unsigned batch,
                  unsigned spread, unsigned stall, unsigned seed)
{
    LDAudio *ring = ld_audio_create(rate, 2);
    assert(ring);
    int16_t pcm[2 * packet], out[1024], scratch[1026];
    for (int i = 0; i < packet; ++i) {
        pcm[2*i] = (int16_t)(i * 100 - 24000);
        pcm[2*i+1] = -pcm[2*i];
    }
    unsigned next = 0, sent = 0;
    Controller c = {0};
    Result r = {0};
    for (int64_t t = 0; t < seconds * rate; t += slice) {
        // Hold packets across one stall, then deliver the backlog in order.
        bool held = t >= 300 * rate && t < 300 * rate + stall * 48;
        while (!held && next * 1000000LL <= t * (1000000 + ppm)) {
            for (unsigned i = 0; i < batch; ++i)
                (void)ld_audio_push(ring, pcm, packet);
            seed = seed * 1664525u + 1013904223u;
            next = ++sent * packet * batch + (seed >> 8) % (spread + 1);
        }

        int delta = c.elapsed >= rate / 20 ? c.direction : 0;
        // Never ask for an extra sample from an emptying ring. Even the
        // shorter request needs a complete unadjusted slice in reserve.
        if (delta && ld_audio_queued(ring) < slice + 1) delta = 0;
        unsigned wanted = (unsigned)((int)slice + delta);
        uint64_t trimmed = ld_audio_trimmed(ring);
        unsigned read = ld_audio_pull(ring, delta ? scratch : out, wanted);
        unsigned depth = ld_audio_queued(ring);
        if (depth > r.peak) r.peak = depth;
        if (read != wanted) {
            assert(!delta);
            c = (Controller){0};
            continue;
        }
        if (delta) {
            interpolate(scratch, wanted, out, slice);
            c.elapsed = 0;
            r.net += delta;
            r.corrections++;
        }
        if (ld_audio_trimmed(ring) != trimmed) c = (Controller){0};
        measure(&c, policy, slice, depth);
    }
    r.gaps = ld_audio_underruns(ring);
    r.dropped = ld_audio_dropped(ring);
    r.padding = ld_audio_padding(ring);
    assert(ld_audio_accepted(ring) == ld_audio_rendered(ring) + ld_audio_trimmed(ring) + ld_audio_queued(ring));
    assert(ld_audio_rendered(ring) + r.padding == (uint64_t)(seconds * rate + r.net));
    assert(r.corrections <= seconds * 20);
    ld_audio_destroy(ring);
    return r;
}

// "worse" counts schedules with any increase in underruns, dropped frames
// or padding vs the unchanged ring. It does not measure sound quality.
// Count corrections separately, even when opposite adjustments cancel.
static void compare(int magnitude, unsigned stallMS, unsigned maxDelay,
                    unsigned firstSeed, unsigned seeds)
{
    const char *names[] = { "ring", "fixed", "learned", "sustained" };
    printf("policy producer_ppm stall_ms cases gaps dropped padding peak corrections net worse\n");
    for (unsigned stall = 0; stall <= stallMS; stall += stallMS)
    for (int ppm = -magnitude; ppm <= magnitude; ppm += magnitude) {
        Result total[policies] = {0};
        int worse[policies] = {0}, n = 0;
        for (unsigned slice = 128; slice <= 512; slice *= 2)
        for (unsigned batch = 1; batch <= 3; batch++)
        for (unsigned jitter = 0; jitter <= maxDelay; jitter += 336)
        for (unsigned i = 0; i < (jitter ? seeds : 1u); i++) {
            unsigned seed = firstSeed + i;
            n++;
            Result base = run(unchanged, ppm, slice, batch, jitter, stall, seed);
            for (Policy p = unchanged; p < policies; ++p) {
                Result r = p == unchanged ? base : run(p, ppm, slice, batch, jitter, stall, seed);
                if (r.gaps > base.gaps || r.dropped > base.dropped || r.padding > base.padding)
                    worse[p]++;
                total[p].gaps += r.gaps;
                total[p].dropped += r.dropped;
                total[p].padding += r.padding;
                total[p].corrections += r.corrections;
                total[p].net += r.net;
                if (r.peak > total[p].peak) total[p].peak = r.peak;
            }
        }
        if (ppm != 0) {
            assert(total[learned].gaps < total[unchanged].gaps);
            assert(total[learned].net * ppm > 0);
            assert(worse[learned] == 0);
        } else if (maxDelay <= 336) {
            assert(total[learned].corrections == 0);
        }
        if (!ppm) assert(total[sustained].corrections == 0);
        for (Policy p = unchanged; p < policies; ++p)
            printf("%s %+d %u %d %llu %llu %llu %u %llu %+d %d\n", names[p], ppm, stall,
                n, total[p].gaps, total[p].dropped, total[p].padding, total[p].peak,
                total[p].corrections, total[p].net, worse[p]);
    }
}

int main(void)
{
    // 0 / 7 ms spreads. Keep a separate stress set with 14 ms jitter
    // and stalls beyond ring capacity. Matched clocks in that second
    // set can still cause spurious corrections. Keep this offline.
    compare(100, 60, 336, 42, 1);
    compare(200, 250, 672, 1, 2);
}
