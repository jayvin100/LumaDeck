#ifndef LUMADECK_AUDIO_H
#define LUMADECK_AUDIO_H

#include <stdint.h>
#include <stdbool.h>

typedef struct LDAudio LDAudio;

// Signed native-endian Opus PCM. All sizes count frames, including stereo.
LDAudio *ld_audio_create(uint32_t rate, uint32_t channels);
void ld_audio_destroy(LDAudio *stream);

// One producer. The borrowed PCM is copied before this returns.
uint32_t ld_audio_push(LDAudio *stream, const int16_t *pcm, uint32_t frames);

// One consumer. Direct calls are for offline tests with no running output unit.
// Always writes the requested number of frames. Returns non-padding frames.
uint32_t ld_audio_pull(LDAudio *stream, int16_t *output, uint32_t frames);
// Consumer with discontinuity ramps. False means the entire output is silent.
bool ld_audio_mix(LDAudio *stream, int16_t *output, uint32_t frames);
// Approximate queue depth, including prefill. For diagnostics only.
uint32_t ld_audio_queued(const LDAudio *stream);
uint64_t ld_audio_underruns(const LDAudio *stream);
// Dropped includes both rejected pushes and stale frames trimmed on pull.
uint64_t ld_audio_dropped(const LDAudio *stream);
uint64_t ld_audio_rejected(const LDAudio *stream);
uint64_t ld_audio_accepted(const LDAudio *stream);
// Sum of remaining frames at each pull, after trims and consumption.
// The counters are sampled independently while a device is running.
uint64_t ld_audio_pulls(const LDAudio *stream);
uint64_t ld_audio_depth_sum(const LDAudio *stream);
uint64_t ld_audio_trimmed(const LDAudio *stream);
// Frames of silence inserted for startup, starvation or recovery.
uint64_t ld_audio_padding(const LDAudio *stream);
uint64_t ld_audio_clock_jumps(const LDAudio *stream);
// Non-padding PCM frames pulled by the output consumer. Excludes discarded backlog.
uint64_t ld_audio_rendered(const LDAudio *stream);

// Serialized control queue only. Starting is optional for offline use.
int32_t ld_audio_start(LDAudio *stream);
void ld_audio_stop(LDAudio *stream);
// Discard the previous output route's backlog after stop, before restart.
void ld_audio_discard_stopped(LDAudio *stream);

#endif
