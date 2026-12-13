// Offline queue behavior. Use actual production push / pull calls with no device.
#include "CAudio.h"
#include <stdio.h>
#include <stdlib.h>
#include <stdint.h>

static int simulate(unsigned slice, unsigned batch, unsigned jitter) {
    LDAudio *ring = ld_audio_create(48000, 2);
    if (!ring) return 1;
    int16_t packet[960] = {0}, out[1024];
    unsigned next = 0, index = 0, padded = 0, peak = 0, start = UINT32_MAX;
    unsigned late = 0;
    for (unsigned time = 0; time < 60 * 48000; time += slice) {
        while (next <= time) {
            for (unsigned i = 0; i < batch; i++)
                if (ld_audio_push(ring, packet, 480) != 480) return 1;
            index++;
            next = index * batch * 480 + index * 97 % (jitter + 1);
        }
        unsigned count = ld_audio_pull(ring, out, slice);
        padded += slice - count;
        if (time >= 48000) late += slice - count;
        if (count && start == UINT32_MAX) start = time;
        unsigned depth = ld_audio_queued(ring);
        if (depth > peak) peak = depth;
    }
    printf("slice %u batch %u spread %u start %u gaps %llu drops %llu silence %u after1s %u peak %u\n",
           slice, batch, jitter, start, (unsigned long long)ld_audio_underruns(ring),
           (unsigned long long)ld_audio_dropped(ring), padded, late, peak);
    int failure = 0;
#ifndef REPORT_ONLY
    if (late || ld_audio_dropped(ring) || ld_audio_underruns(ring) > 2 || peak > 2400 ||
        padded + ld_audio_rendered(ring) != 60 * 48000) {
        fprintf(stderr, "Queue recovery limit exceeded\n");
        failure = 1;
    }
#endif
    ld_audio_destroy(ring);
    return failure;
}

int main(void) {
    for (unsigned batch = 1; batch <= 3; batch++)
        for (unsigned jitter = 0; jitter <= 672; jitter += 336)
            for (unsigned slice = 128; slice <= 512; slice *= 2)
                if (simulate(slice, batch, jitter)) return 1;
    return 0;
}
