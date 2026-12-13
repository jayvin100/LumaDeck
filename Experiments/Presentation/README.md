# Actual presentation experiment

This lab runs synthetic HEVC through Replay, VideoDecoder and the production Metal renderer. It contains no session code. The app still presents immediately. Except for `test` and `build`, use a free display. The borderless 3024×1964 window must stay visible. Keep brightness fixed. Partial obstruction can go undetected.

```sh
Experiments/Presentation/run.sh test
Experiments/Presentation/run.sh verify Playback target jitter 12
Experiments/Presentation/run.sh verify Playback split burst
Experiments/Presentation/run.sh verify Playback fresh paired
LUMADECK_BENCHMARK=1 Experiments/Presentation/schedule.sh jitter target 12 Playback
LUMADECK_BENCHMARK=1 Experiments/Presentation/schedule.sh steady split
LUMADECK_BENCHMARK=1 Experiments/Presentation/schedule.sh burst split-target 14
```

`test` checks profiles, target phase across missing images and callback accounting without a window. `verify` checks 120 measured pictures without printing timing. Each timing run warms up for 120 and measures 600. Keep output in ignored storage.

`schedule.sh [profile] [candidate] [delay-ms] [quality]` defaults to `jitter target 12 Playback`. It prints fixture hashes and takes one idle preflight for eight serial launches under the same lock, about 100 seconds of screen use. Against immediate arrival A, the order is ABBA for mixed and BAAB for motion, interleaved by clip. Each cell has 1,200 due pictures. A failed preflight stops the series. For fresh gates per run on mixed input use `LUMADECK_BENCHMARK=1 Experiments/Presentation/run.sh bench Playback target jitter 12`. The older `run.sh compare` (arrival, link, dense arrival and reverse) and `paired.sh` (immediate playback vs dense on both inputs) remain available.

## Schedules and inputs

- `arrival` offers each decoded frame to the latest-frame mailbox. `target` uses the same single GPU slot and calls `present(_:atTime:)` at the first compressed arrival plus source index / 60 plus a fixed 1–33 ms. Warmup and measurement anchor separately. Jitter, replacements and late targets never move that phase. `targeted` counts requests, `lateTargets` counts targets already due at the call. Only actual drawable presentation callbacks earn credit.
- `split` commits reconstruction before requesting a drawable, then waits for both before composition. One frame still owns the GPU slot. `split-target` adds the fixed target. `gpuMS` sums both command durations for submitted frames and excludes the host wait. `discardedGPUMS` reports reconstruction work on frames replaced after the wait. Direct without an injected scaler has no reconstruction to split.
- `fresh` keeps a frame younger than 8.33 ms if the next frame arrives during drawable acquisition. The normal latest-frame mailbox still accepts replacements. Test both latency and delivery before considering any change to playback.
- `link` adds one pending image before the renderer and releases at most one new image per CADisplayLink tick (60–120 Hz, 120 preferred). No schedule repeats a drawable to fill gaps.
- `steady` leaves Replay untouched. `jitter` delays compressed input by a repeating 0–6 ms sequence. `burst` delays one image by 14 ms every 30 sources, aiming for a 2.7 ms pair. `paired` alternates 12 ms and 0 ms of delay for approximately 28.7 and 4.7 ms interarrival intervals. This is a synthetic stress case. The serial replay queue waits before stamping actual arrival. Check `inputIntervalMS` and `maxSourceLatenessMS` for timer overshoot and Replay rephasing.

## Reading results

Divide `presented` and every deadline count by **due**, including replaced, rejected and skipped sources. Incomplete callback drains and GPU failures invalidate a run. `withinOnePeriod`, `within25ms` and `withinTwoPeriods` use each actual compressed arrival. `scheduledOnePeriod`, `scheduled25ms` and `scheduledTwoPeriods` use first measured arrival plus index / 60. The budgets are 16.67, 25 and 33.33 ms. Neither timeline includes network, game or input.

Compare delivery (goal ≥99.5%) and `within25ms` (≥99%) alongside `latencyMS` for displayed images and `intervalMS` between them. Reject a persistent extra frame of latency. Percentiles are 0.125 ms upper bin edges. Variance is population variance. Validate stable refresh independently before interpreting gaps. Display-link callback counts do not establish refresh rate.

Load samples and callbacks span the first to last measured arrivals. CPU cores used equal process CPU seconds divided by elapsed sample time. Peak RSS includes setup. GPU utilization is system-wide and may be unavailable. Sampling on the main loop can affect link timing. This short screen test cannot establish thermal stability.
