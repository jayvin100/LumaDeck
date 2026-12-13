#include "CAudio.h"
#include <AudioToolbox/AudioToolbox.h>
#include <stdbool.h>
#include <stdatomic.h>
#include <stdlib.h>
#include <string.h>

_Static_assert(ATOMIC_LLONG_LOCK_FREE == 2, "Audio counters must be lock free");
// Accommodate two large pulls while waiting for prefill. The ordinary
// playback and trim targets below are independent of this storage bound.
enum { capacity = 16384, backlog = 8192 };

struct LDAudio {
    uint32_t rate, channels;
    AudioUnit unit;
    // Only the producer advances written, only the consumer advances read.
    // A release publishes completed copies to the other end of the ring.
    _Atomic uint64_t written, read, overruns, underruns, trimmed, rendered, padding;
    uint64_t lastOverrun;
    bool primed, recovering;
    uint32_t refill;
    int16_t previous[2], ramp_from[2];
    uint32_t ramp_left;
    bool playing, clock_valid;
    double next_sample;
    _Atomic uint64_t clock_jumps, pulls, depth_sum;
    int16_t samples[capacity * 2];
};

LDAudio *ld_audio_create(uint32_t rate, uint32_t channels)
{
    if (channels != 1 && channels != 2) return NULL;
    if (rate != 8000 && rate != 12000 && rate != 16000 &&
        rate != 24000 && rate != 48000) return NULL;
    LDAudio *s = calloc(1, sizeof(*s));
    if (s) {
        s->rate = rate;
        s->channels = channels;
    }
    return s;
}

uint32_t ld_audio_push(LDAudio *s, const int16_t *pcm, uint32_t frames)
{
    const uint64_t w = atomic_load_explicit(&s->written, memory_order_relaxed);
    const uint64_t r = atomic_load_explicit(&s->read, memory_order_acquire);
    if (frames > capacity - (w - r)) {
        // Never overwrite a reader. Signal a discontinuity so the consumer
        // can flush the backlog instead of playing stale audio after a stall.
        atomic_fetch_add_explicit(&s->overruns, frames, memory_order_release);
        return 0;
    }
    const uint32_t at = w % capacity;
    const uint32_t first = frames < capacity - at ? frames : capacity - at;
    const size_t stride = s->channels * sizeof(int16_t);
    memcpy(s->samples + at * s->channels, pcm, first * stride);
    if (first < frames)
        memcpy(s->samples, pcm + first * s->channels, (frames - first) * stride);
    atomic_store_explicit(&s->written, w + frames, memory_order_release);
    return frames;
}

uint32_t ld_audio_pull(LDAudio *s, int16_t *output, uint32_t frames)
{
    const uint64_t rejected = atomic_load_explicit(&s->overruns, memory_order_acquire);
    uint64_t r = atomic_load_explicit(&s->read, memory_order_relaxed);
    const uint64_t w = atomic_load_explicit(&s->written, memory_order_acquire);
    uint32_t available = (uint32_t)(w - r);
    // A 480-frame packet cannot cover two 256-frame hardware pulls before
    // the next 10 ms packet. Keep a packet in reserve after the first pull.
    const uint32_t packet = s->rate / 100;
    const uint32_t prefill = frames > capacity - packet ? capacity : packet + frames;
    // Assess backlog *after* satisfying this callback. Otherwise a burst can
    // repeatedly trigger a trim just before the next producer gap. After a
    // starvation allow one more packet of variation until the route resets.
    const uint32_t window = frames > packet ? frames : packet;
    const uint64_t normal = 4ull * window + frames + (s->recovering ? packet : 0);
    // A large pull followed by grouped packets may need up to three
    // packets in reserve. Do not change the startup or speaker targets.
    const uint32_t limit = backlog - 2 * packet;
    const uint32_t reserve = prefill > capacity - 2 * packet ? capacity : prefill + 2 * packet;
    const uint32_t ceiling = reserve > limit ? reserve : limit;
    const uint32_t high = normal > ceiling ? ceiling : (uint32_t)normal;
    uint32_t skip = 0;
    if (rejected != s->lastOverrun) {
        skip = available;
        s->lastOverrun = rejected;
        s->primed = false;
    } else if (available >= high) {
        skip = available - (normal > ceiling ? reserve : prefill);
    }
    if (skip) {
        r += skip;
        available -= skip;
        atomic_fetch_add_explicit(&s->trimmed, skip, memory_order_relaxed);
    }
    if (s->refill) {
        s->refill -= frames < s->refill ? frames : s->refill;
    } else if (available >= prefill) s->primed = true;
    uint32_t count = s->primed ? (available < frames ? available : frames) : 0;
    const uint32_t at = r % capacity;
    const uint32_t first = count < capacity - at ? count : capacity - at;
    const size_t stride = s->channels * sizeof(int16_t);
    memcpy(output, s->samples + at * s->channels, first * stride);
    if (first < count)
        memcpy(output + first * s->channels, s->samples, (count - first) * stride);
    if (count < frames) {
        memset(output + count * s->channels, 0, (frames - count) * stride);
        atomic_fetch_add_explicit(&s->padding, frames - count, memory_order_relaxed);
        if (s->primed) {
            atomic_fetch_add_explicit(&s->underruns, 1, memory_order_relaxed);
            // One continuous recovery interval of at least 10 ms, including
            // this short pull. Resume on a callback boundary after prefill.
            const uint32_t missing = frames - count;
            s->refill = missing < packet ? packet - missing : 0;
            s->recovering = true;
            s->primed = false;
        }
    }
    // Measure remaining frames against this pull's snapshot. A concurrent
    // producer may already have added more. No locks or callback allocations.
    atomic_fetch_add_explicit(&s->depth_sum, available - count, memory_order_relaxed);
    atomic_fetch_add_explicit(&s->pulls, 1, memory_order_relaxed);
    atomic_fetch_add_explicit(&s->rendered, count, memory_order_relaxed);
    atomic_store_explicit(&s->read, r + count, memory_order_release);
    return count;
}

uint32_t ld_audio_queued(const LDAudio *s)
{
    // Reading the consumer first pairs with its publication of consumed
    // samples. If both ends advance between loads, cap the stale estimate.
    const uint64_t r = atomic_load_explicit(&s->read, memory_order_acquire);
    const uint64_t w = atomic_load_explicit(&s->written, memory_order_acquire);
    return w - r < capacity ? (uint32_t)(w - r) : capacity;
}

uint64_t ld_audio_accepted(const LDAudio *s)
{
    return atomic_load_explicit(&s->written, memory_order_relaxed);
}

uint64_t ld_audio_pulls(const LDAudio *s)
{
    return atomic_load_explicit(&s->pulls, memory_order_relaxed);
}

uint64_t ld_audio_depth_sum(const LDAudio *s)
{
    return atomic_load_explicit(&s->depth_sum, memory_order_relaxed);
}

uint64_t ld_audio_rejected(const LDAudio *s)
{
    return atomic_load_explicit(&s->overruns, memory_order_relaxed);
}

uint64_t ld_audio_trimmed(const LDAudio *s)
{
    return atomic_load_explicit(&s->trimmed, memory_order_relaxed);
}

uint64_t ld_audio_padding(const LDAudio *s)
{
    return atomic_load_explicit(&s->padding, memory_order_relaxed);
}

uint64_t ld_audio_rendered(const LDAudio *s)
{
    return atomic_load_explicit(&s->rendered, memory_order_relaxed);
}

uint64_t ld_audio_underruns(const LDAudio *s)
{
    return atomic_load_explicit(&s->underruns, memory_order_relaxed);
}

uint64_t ld_audio_dropped(const LDAudio *s)
{
    return atomic_load_explicit(&s->overruns, memory_order_relaxed)
        + atomic_load_explicit(&s->trimmed, memory_order_relaxed);
}

// Keep continuous PCM intact. A short tail (even a single missing frame)
// must not squeeze a 1 ms transition into the end of this callback. Carry
// its phase and original sample across callbacks. A new discontinuity starts
// from the last actual output, including any unfinished transition.
static void transition(LDAudio *s, int16_t *out, uint32_t frames, bool begin)
{
    const uint32_t span = s->rate / 1000;
    if (begin) {
        s->ramp_left = span;
        for (uint32_t c = 0; c < s->channels; ++c)
            s->ramp_from[c] = s->previous[c];
    }
    const uint32_t length = frames < s->ramp_left ? frames : s->ramp_left;
    for (uint32_t i = 0; i < length; ++i) {
        const int32_t phase = (int32_t)(span - s->ramp_left + i + 1);
        for (uint32_t c = 0; c < s->channels; ++c) {
            const int32_t value = out[i * s->channels + c];
            const int32_t start = s->ramp_from[c];
            out[i * s->channels + c] = (int16_t)(start + (value - start) * phase / (int32_t)span);
        }
    }
    s->ramp_left -= length;
    for (uint32_t c = 0; c < s->channels; ++c)
        s->previous[c] = out[(frames - 1) * s->channels + c];
}

bool ld_audio_mix(LDAudio *s, int16_t *output, uint32_t frames)
{
    if (!frames) return false;
    const uint64_t before = ld_audio_trimmed(s);
    const uint32_t count = ld_audio_pull(s, output, frames);
    // Don't mark a continuation of the fade to silence as silent.
    const bool audible = count || s->playing || s->ramp_left;
    if (count)
        transition(s, output, count, !s->playing || ld_audio_trimmed(s) != before);
    if (count < frames && audible)
        transition(s, output + count * s->channels, frames - count, count || s->playing);
    s->playing = count == frames;
    return audible;
}

uint64_t ld_audio_clock_jumps(const LDAudio *s)
{
    return atomic_load_explicit(&s->clock_jumps, memory_order_relaxed);
}

static OSStatus render(void *context, AudioUnitRenderActionFlags *flags,
                       const AudioTimeStamp *when, UInt32 bus, UInt32 frames,
                       AudioBufferList *data)
{
    (void)bus;
    LDAudio *s = context;
    if (!data || data->mNumberBuffers != 1 || !data->mBuffers[0].mData ||
        data->mBuffers[0].mDataByteSize < frames * s->channels * sizeof(int16_t))
        return kAudio_ParamError;
    // Detect a discontinuity in the output unit's sample timeline even if
    // the PCM queue never emptied. Store only a count in the trial report.
    if (when && (when->mFlags & kAudioTimeStampSampleTimeValid)) {
        const double delta = when->mSampleTime - s->next_sample;
        if (s->clock_valid && (delta > 0.5 || delta < -0.5))
            atomic_fetch_add_explicit(&s->clock_jumps, 1, memory_order_relaxed);
        s->next_sample = when->mSampleTime + frames;
        s->clock_valid = true;
    } else s->clock_valid = false;
    if (!ld_audio_mix(s, data->mBuffers[0].mData, frames))
        *flags |= kAudioUnitRenderAction_OutputIsSilence;
    return noErr;
}

int32_t ld_audio_start(LDAudio *s)
{
    if (s->unit) return noErr;
    // DefaultOutput tracks the user's output selection and converts the
    // client's linear PCM as needed. Never change device-wide settings.
    AudioComponentDescription desc = {
        .componentType = kAudioUnitType_Output,
        .componentSubType = kAudioUnitSubType_DefaultOutput,
        .componentManufacturer = kAudioUnitManufacturer_Apple
    };
    AudioComponent component = AudioComponentFindNext(NULL, &desc);
    if (!component) return kAudioUnitErr_FailedInitialization;
    AudioUnit unit = NULL;
    OSStatus status = AudioComponentInstanceNew(component, &unit);
    if (status) return status;
    AudioStreamBasicDescription format = {
        .mSampleRate = s->rate,
        .mFormatID = kAudioFormatLinearPCM,
        .mFormatFlags = kLinearPCMFormatFlagIsSignedInteger | kLinearPCMFormatFlagIsPacked,
        .mBytesPerPacket = 2 * s->channels,
        .mFramesPerPacket = 1,
        .mBytesPerFrame = 2 * s->channels,
        .mChannelsPerFrame = s->channels,
        .mBitsPerChannel = 16
    };
    AURenderCallbackStruct callback = { render, s };
    status = AudioUnitSetProperty(unit, kAudioUnitProperty_StreamFormat,
                                  kAudioUnitScope_Input, 0, &format, sizeof(format));
    if (!status)
        status = AudioUnitSetProperty(unit, kAudioUnitProperty_SetRenderCallback,
                                      kAudioUnitScope_Input, 0, &callback, sizeof(callback));
    if (!status) status = AudioUnitInitialize(unit);
    if (!status) {
        status = AudioOutputUnitStart(unit);
        if (status) AudioUnitUninitialize(unit);
    }
    if (status) AudioComponentInstanceDispose(unit);
    else s->unit = unit;
    return status;
}

void ld_audio_stop(LDAudio *s)
{
    if (s->unit) {
        AudioOutputUnitStop(s->unit);
        AudioUnitUninitialize(s->unit);
        AudioComponentInstanceDispose(s->unit);
        s->unit = NULL;
    }
    s->clock_valid = false;
    s->playing = false;
    s->ramp_left = 0;
    s->previous[0] = s->previous[1] = 0;
    s->primed = false;
    s->recovering = false;
    s->refill = 0;
}

void ld_audio_discard_stopped(LDAudio *s)
{
    if (s->unit) return;
    // Only the control queue owns the reader while the unit is stopped.
    // A concurrent write published after this snapshot stays available.
    s->lastOverrun = atomic_load_explicit(&s->overruns, memory_order_acquire);
    const uint64_t r = atomic_load_explicit(&s->read, memory_order_relaxed);
    const uint64_t w = atomic_load_explicit(&s->written, memory_order_acquire);
    atomic_store_explicit(&s->read, w, memory_order_release);
    atomic_fetch_add_explicit(&s->trimmed, w - r, memory_order_relaxed);
}

void ld_audio_destroy(LDAudio *s)
{
    if (!s) return;
    ld_audio_stop(s);
    free(s);
}
