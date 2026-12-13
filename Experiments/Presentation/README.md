# Actual presentation experiment

This lab runs synthetic HEVC through Replay, VideoDecoder and the production Metal renderer. It contains no session code. The app still presents immediately. Except for `test` and `build`, use a free display. The borderless 3024×1964 window must stay visible. Keep brightness fixed. Partial obstruction can go undetected.

```sh
Experiments/Presentation/run.sh test
Experiments/Presentation/run.sh verify Playback target jitter 12
Experiments/Presentation/run.sh verify Playback split burst
Experiments/Presentation/run.sh verify Playback fresh paired
Experiments/Presentation/run.sh verify Playback minimum paired 13.5
Experiments/Presentation/run.sh verify Playback hint staggered
LUMADECK_LAB_BADGE=1 Experiments/Presentation/run.sh verify Playback split-duo-target paired 24
LUMADECK_BENCHMARK=1 Experiments/Presentation/schedule.sh jitter target 12 Playback
LUMADECK_BENCHMARK=1 Experiments/Presentation/schedule.sh steady split
LUMADECK_BENCHMARK=1 Experiments/Presentation/schedule.sh burst split-target 14
```

`test` checks profiles, target phase across missing images and callback accounting without a window. `verify` checks 120 measured pictures without printing timing. Each timing run warms up for 120 and measures 600. Keep output in ignored storage.

`schedule.sh [profile] [candidate] [delay-ms] [quality]` defaults to `jitter target 12 Playback`. It prints fixture hashes and takes one idle preflight for eight serial launches under the same lock, about 100 seconds of screen use. Against immediate arrival A, the order is ABBA for mixed and BAAB for motion, interleaved by clip. Each cell has 1,200 due pictures. A failed preflight stops the series. For fresh gates per run on mixed input use `LUMADECK_BENCHMARK=1 Experiments/Presentation/run.sh bench Playback target jitter 12`. The older `run.sh compare` (arrival, link, dense arrival and reverse) and `paired.sh` (immediate playback vs dense on both inputs) remain available.

## Schedules and inputs

- Set `LUMADECK_LAB_BADGE=1` to put the video inside a layer-backed container with a separate changing label above the surface. This approximates a live measurement overlay. The ordinary lab uses a bare borderless surface. Compare each layout separately.
- `duo` limits the drawable pool to two while keeping immediate submission. `split-duo` adds early reconstruction, and `split-duo-target` also requests fixed target times. Check the reported drawable limit. A small pool can stall the renderer.
- `hint` asks for the same display-link rate as `link`, but still passes every frame to the renderer immediately. `linkPeriodMS` summarizes the difference between the link's target timestamp and timestamp. It does not establish actual screen refresh.
- `arrival` offers each decoded frame to the latest-frame mailbox. `target` uses the same single GPU slot and calls `present(_:atTime:)` at the first compressed arrival plus source index / 60 plus a fixed 1–33 ms. Warmup and measurement anchor separately. Jitter, replacements and late targets never move that phase. `targeted` counts requests, `lateTargets` counts targets already due at the call. Only actual drawable presentation callbacks earn credit.
- `minimum` requests a minimum interval from the preceding actual presentation. Try 13.5 ms on paired input and check for added latency, replacements and skipped drawables. No source-time deadline is used to schedule this mode.
- `split` commits reconstruction before requesting a drawable and enqueues composition on the same ordered GPU queue once the drawable arrives. It waits for both completions to record GPU times. A discarded split frame drains the early command before reusing the slot. One frame still owns the GPU slot. `split-target` adds the fixed target. `gpuMS` measures the union of the two GPU time intervals on submitted frames. This excludes both overlap and idle time between commands. `discardedGPUMS` reports reconstruction work on frames replaced after the wait. Direct without an injected scaler has no reconstruction to split.
- `fresh` keeps a frame younger than 8.33 ms if the next frame arrives during drawable acquisition. The normal latest-frame mailbox still accepts replacements. Test both latency and delivery before considering any change to playback.
- `link` adds one pending image before the renderer and releases at most one new image per CADisplayLink tick (60–120 Hz, 120 preferred). No schedule repeats a drawable to fill gaps.
- `steady` assigns each compressed image a 60 Hz deadline. `jitter` delays compressed input by a repeating 0–6 ms sequence. `burst` delays one image by 14 ms every 30 sources, aiming for a 2.7 ms pair. `staggered` mixes regularly spaced frames with close pairs on a repeating 20-frame pattern. `paired` alternates 12 ms and 0 ms of delay for approximately 28.7 and 4.7 ms interarrival intervals. This is a synthetic stress case. The lab borrows the replay fixture’s indexed units on a serial queue. A single Mach deadline per image includes the deliberate delay, measured from a fixed origin. The queue stamps actual arrival just before decode. `maxSourceLatenessMS` includes deliberate delay against 60 Hz. `maxProfileErrorMS` reports the largest absolute error against the requested pattern, relative to the first measured arrival. Inspect both and `inputIntervalMS` before accepting results. The lab requests a user-interactive input queue and latency-critical activity to reduce timer coalescing. This can affect power and scheduling. Ordinary app replay uses its own pacing and process activity.

## Reading results

Divide `presented` and every deadline count by **due**, including replaced, rejected and skipped sources. Incomplete callback drains and GPU failures invalidate a run. `withinOnePeriod`, `within25ms` and `withinTwoPeriods` use each actual compressed arrival. `scheduledOnePeriod`, `scheduled25ms` and `scheduledTwoPeriods` use first measured arrival plus index / 60. The budgets are 16.67, 25 and 33.33 ms. Neither timeline includes network, game or input.

For completed frames, `drawableWaitMS` measures time inside `nextDrawable()`. `replacedDrawableWaitMS` reports positive waits separately when a newer picture superseded the current one after acquisition. Mailbox replacements before acquisition contribute to neither histogram. For frames with a positive interval, `gpuEndToDisplayMS` measures the time from GPU completion to actual presentation. Inspect the sample counts. Compute root mean square deviation from a 60 fps cadence as `sqrt(intervalMS.variance + (intervalMS.mean - 1000/60)^2)` in ms. This includes both fast and slow intervals and is less sensitive to rounding near 25 ms.

Compare delivery (goal ≥99.5%) and `within25ms` (≥99%) alongside `latencyMS` for displayed images and `intervalMS` between them. Reject a persistent extra frame of latency. Percentiles are 0.125 ms upper bin edges. Variance is population variance. Validate stable refresh independently before interpreting gaps. Display-link callback counts do not establish refresh rate.

Load samples and callbacks span the first to last measured arrivals. CPU cores used equal process CPU seconds divided by elapsed sample time. Peak RSS includes setup. GPU utilization is system-wide and may be unavailable. Sampling on the main loop can affect link timing. This short screen test cannot establish thermal stability.
