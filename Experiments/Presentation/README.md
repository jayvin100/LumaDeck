# Actual presentation experiment

This lab runs synthetic HEVC through Replay, VideoDecoder and the production Metal renderer. It contains no session code. The app still presents immediately. Except for `test` and `build`, use a free display. The default borderless 3024×1964 window must stay visible. Fullscreen visits activate the lab and change Spaces. Arrange a free display before either mode. Keep brightness fixed. Partial obstruction can go undetected.

```sh
Experiments/Presentation/run.sh test
LUMADECK_LAB_SURFACE=fullscreen Experiments/Presentation/run.sh verify Playback arrival steady5994
LUMADECK_LAB_SURFACE=fullscreen LUMADECK_LAB_HANDOFF=1 Experiments/Presentation/run.sh verify Playback arrival steady5994
LUMADECK_BENCHMARK=1 Experiments/Presentation/surfaces.sh steady5994 motion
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

`test` checks profiles, target phase across missing images and callback accounting without a window. `verify` checks 120 measured pictures without printing timing. Each timing run warms up for 120 and measures 600 or 2,160 pictures according to its input clock. Keep output in ignored storage.

`schedule.sh [profile] [candidate] [delay-ms] [quality]` defaults to `jitter target 12 Playback`. It prints fixture hashes and takes one idle preflight for eight serial launches under the same lock, about 100 seconds of screen use. Against immediate arrival A, the order is ABBA for mixed and BAAB for motion, interleaved by clip. Each short cell has 1,200 due pictures. For the longer clocks, allow over five minutes and count 4,320 due pictures per cell. A failed preflight stops the series. For fresh gates per run on mixed input use `LUMADECK_BENCHMARK=1 Experiments/Presentation/run.sh bench Playback target jitter 12`. The older `run.sh compare` (arrival, link, dense arrival and reverse) and `paired.sh` (immediate playback vs dense on both inputs) remain available.

## Output and display path

`LUMADECK_LAB_OUTPUT=own` is the default and matches playback: no EDR metadata and the shader's highlight roll-off. `system` is the named reference from builds through 14, which hands highlights to the system HDR10 tone mapper and is composited. Each result records `systemToneMap` and the last `headroom`. To read the display path, add `MTL_HUD_ENABLED=1` to a fullscreen run and look at the HUD's Direct or Composited line. There is no API for it.

The `unsynced` and `unsynced-duo` schedules turn display sync off. They measured well and [tore visibly](../../Docs/BENCHMARKS.md#presentation-without-display-sync-rejected). Presentation timestamps cannot show a tear, so no timing result from them can promote them.

## Window and process activity

The default `LUMADECK_LAB_SURFACE=borderless` uses a passive accessory window and latency-critical activity. `fullscreen` runs the regular foreground app policy, the production Shell, its actual video surface and the playback activity settings. It waits for active, visible native fullscreen before decoding and leaves the Space before the next visit. The optional handoff test holds one acquired target for 40 ms during verification, then requires a newer displayed frame without a second wait. Timed trials reject this injection. It requires 3024 pixels of width with room for 1701 active rows. The backing height can vary around the camera area. Compare the reported extents. The executable still uses synthetic input and lab accounting. It has no session, sound, controller or automatic archive.

Use `LUMADECK_LAB_ACTIVITY=playback` or `critical` to vary process activity separately. With a free display, verify the foreground transition first. Then `surfaces.sh [profile] [fixture|motion]` holds one idle gate over two visits to each of four combinations, reversing their order halfway through. All eight visits use immediate playback and no badge. Compare both windows at each activity level and both activity levels within each window. After a successful run, use `python3 Experiments/Presentation/surfaces.py <log-path>` to validate the order and paired sample counts and report arrival-to-display, GPU-to-display, wait and cadence summaries. Repeat blocks to assess spread. Start with delivery, arrival-to-display tails, matched GPU-end-to-display samples, drawable waits and interval distributions. A window effect can include activation, geometry and system composition. Inspect the live path separately before inferring its delay.

### Fullscreen refresh request

With a free display and the [reference clip](../Reference/README.md) prepared, compare immediate playback with and without a CADisplayLink requesting 120 Hz as its minimum, preferred and maximum rate. Both arms submit on arrival. The link never drives presentation. The optional fifth argument to `schedule.sh` replaces the mixed clip with the reference in both halves of the trial.

```sh
LUMADECK_LAB_SURFACE=fullscreen LUMADECK_LAB_ACTIVITY=playback LUMADECK_LAB_BADGE=0 \
  LUMADECK_BENCHMARK=1 Experiments/Presentation/schedule.sh steady5994 hint120 12 Playback reference >.build/cadence.log 2>&1
python3 -B Experiments/Presentation/cadence.py .build/cadence.log
```

Check the nominal mode and callback intervals against the actual display interval counts. Neither a rate request nor a nominal 120 Hz mode guarantees 8.33 ms refresh intervals. A reported mode of zero or a missing value provides no rate information. The command never changes system display settings.

`displayDeadlines` partitions displayed frames. A late picture can have finished GPU work after its 25 ms deadline, or have finished on time and reached the display late. A missing or inconsistent GPU endpoint on a late picture counts as unknown. Skips, rejections and replacements always miss the deadline and stay in the denominator. A GPU finish just before the deadline may still leave insufficient presentation time. These counts alone do not identify the cause of a delay.

## Schedules and inputs

- Set `LUMADECK_LAB_BADGE=1` to put the video inside a layer-backed container with a separate changing label above the surface. This approximates a live measurement overlay. In fullscreen this uses the actual playback badge. The ordinary borderless lab uses a bare surface. Compare each layout separately.
- `duo` limits the drawable pool to two while keeping immediate submission. `split-duo` adds early reconstruction, and `split-duo-target` also requests fixed target times. Check the reported drawable limit. A small pool can stall the renderer.
- `hint` asks for the same display-link rate as `link`, but still passes every frame to the renderer immediately. `linkPeriodMS` summarizes the difference between the link's target timestamp and timestamp. It does not establish actual screen refresh.
- `arrival` offers each decoded frame to the latest-frame mailbox. `target` uses the same single GPU slot and calls `present(_:atTime:)` on the nominal source clock plus a fixed 1–33 ms. The anchor removes any deliberate delay on the first compressed arrival. Warmup and measurement anchor separately. Jitter, replacements and late targets never move that phase. `targeted` counts requests, `lateTargets` counts targets already due at the call. Only actual drawable presentation callbacks earn credit.
- `minimum` requests a minimum interval from the preceding actual presentation. Try 13.5 ms on paired input and check for added latency, replacements and skipped drawables. No source-time deadline is used to schedule this mode.
- `split` commits reconstruction before requesting a drawable and enqueues composition on the same ordered GPU queue once the drawable arrives. It waits for both completions to record GPU times. A discarded split frame drains the early command before reusing the slot. One frame still owns the GPU slot. `split-target` adds the fixed target. `gpuMS` measures the union of the two GPU time intervals on submitted frames. This excludes both overlap and idle time between commands. `discardedGPUMS` reports reconstruction work on frames replaced after the wait. Direct without an injected scaler has no reconstruction to split.
- `fresh` keeps a frame younger than 8.33 ms if the next frame arrives during drawable acquisition. The normal latest-frame mailbox still accepts replacements. Test both latency and delivery before considering any change to playback.
- `link` adds one pending image before the renderer and releases at most one new image per CADisplayLink tick (60–120 Hz, 120 preferred). No schedule repeats a drawable to fill gaps.
- `steady60` and `steady5994` measure 2,160 images at 60 and 60,000/1,001 Hz. The requested span of 2,160 periods differs by 36 ms. `jitter60` and `jitter5994` use those clocks and rotate the 0–6 ms delay table one entry per 60 pictures to vary its phase relative to keyframes. Each group keeps the same delay distribution. These rates probe sensitivity to clock mismatch. They do not identify the console rate.
- `steady` assigns each compressed image a 60 Hz deadline. `jitter` delays compressed input by a repeating 0–6 ms sequence. `burst` delays one image by 14 ms every 30 sources, aiming for a 2.7 ms pair. `staggered` mixes regularly spaced frames with close pairs on a repeating 20-frame pattern. `paired` alternates 12 ms and 0 ms of delay for approximately 28.7 and 4.7 ms interarrival intervals. This is a synthetic stress case. The lab borrows the replay fixture’s indexed units on a serial queue. A single Mach deadline per image includes the deliberate delay, measured from a fixed origin. The queue stamps actual arrival just before decode. `maxSourceLatenessMS` includes deliberate delay against the selected nominal rate. `maxProfileErrorMS` reports the largest absolute error against the requested pattern, relative to the first measured arrival. Inspect both and `inputIntervalMS` before accepting results. The lab requests a user-interactive input queue and latency-critical activity to reduce timer coalescing. This can affect power and scheduling. Ordinary app replay uses its own pacing and process activity.

## Reading results

Divide `presented` and every deadline count by **due**, including replaced, rejected and skipped sources. Incomplete callback drains and GPU failures invalidate a run. `withinOnePeriod`, `within25ms` and `withinTwoPeriods` use each actual compressed arrival. `scheduledOnePeriod`, `scheduled25ms` and `scheduledTwoPeriods` use the nominal source clock. One- and two-period budgets follow that rate. The 25 ms budget stays fixed. Neither timeline includes network, game or input.

For completed frames, `drawableWaitMS` measures time inside `nextDrawable()`, including a zero when a new picture uses a previously acquired target. `replacedDrawableWaitMS` reports positive waits separately when a newer picture superseded the current one after acquisition. Mailbox replacements before acquisition contribute to neither histogram. For frames with a positive interval, `gpuEndToDisplayMS` measures the time from GPU completion to actual presentation. Inspect the sample counts. Compute root mean square deviation from a 60 fps cadence as `sqrt(intervalMS.variance + (intervalMS.mean - 1000/60)^2)` in ms. This includes both fast and slow intervals and is less sensitive to rounding near 25 ms.

The `displayGrid120Hz` and `postGPUGrid120Hz` fields group positive intervals within 0.5 ms of one, two, three, four or at least five ideal 120 Hz periods. `offGrid` includes the rest. The overlapping `over26ms` counter distinguishes longer stalls from small variations around 25 ms. Check totals against the corresponding interval sample counts. These bins cannot identify a panel refresh rate or prove fixed refresh.

Compare delivery (goal ≥99.5%) and `within25ms` (≥99%) alongside `latencyMS` for displayed images and `intervalMS` between them. Reject a persistent extra frame of latency. Percentiles are 0.125 ms upper bin edges. Variance is population variance. Validate stable refresh independently before interpreting gaps. Display-link callback counts do not establish refresh rate.

Load samples and callbacks span the first to last measured arrivals. CPU cores used equal process CPU seconds divided by elapsed sample time. Peak RSS includes setup. GPU utilization is system-wide and may be unavailable. Sampling on the main loop can affect link timing. This short screen test cannot establish thermal stability.
