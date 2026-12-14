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
LUMADECK_LAB_SURFACE=fullscreen LUMADECK_LAB_CLIP=repeat30 Experiments/Presentation/run.sh verify Playback hold-small live5994 12.5
LUMADECK_BENCHMARK=1 Experiments/Presentation/spacing.sh
```

`test` checks profiles, target phase across missing images, the spacing arms and callback accounting without a window. `verify` checks 120 measured pictures without printing timing, on the mixed fixture unless `LUMADECK_LAB_CLIP` names `motion`, `repeat30` or `reference`. Each timing run warms up for 120 and measures 600 or 2,160 pictures according to its input clock. Keep output in ignored storage.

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
- `minimum` requests a minimum interval from the preceding actual presentation. Try 13.5 ms on paired input and check for added latency, replacements and skipped drawables. No source-time deadline is used to schedule this mode. `hold-all` is the same request under the name the [spacing series](#picture-spacing-on-a-30-in-60-stream) uses. `hold-small` makes it only before a small picture. `timed` presents at a fitted source time.
- `split` commits reconstruction before requesting a drawable and enqueues composition on the same ordered GPU queue once the drawable arrives. It waits for both completions to record GPU times. A discarded split frame drains the early command before reusing the slot. One frame still owns the GPU slot. `split-target` adds the fixed target. `gpuMS` measures the union of the two GPU time intervals on submitted frames. This excludes both overlap and idle time between commands. `discardedGPUMS` reports reconstruction work on frames replaced after the wait. Direct without an injected scaler has no reconstruction to split.
- `fresh` keeps a frame younger than 8.33 ms if the next frame arrives during drawable acquisition. The normal latest-frame mailbox still accepts replacements. Test both latency and delivery before considering any change to playback.
- `link` adds one pending image before the renderer and releases at most one new image per CADisplayLink tick (60–120 Hz, 120 preferred). No schedule repeats a drawable to fill gaps.
- `steady60` and `steady5994` measure 2,160 images at 60 and 60,000/1,001 Hz. The requested span of 2,160 periods differs by 36 ms. `jitter60` and `jitter5994` use those clocks and rotate the 0–6 ms delay table one entry per 60 pictures to vary its phase relative to keyframes. Each group keeps the same delay distribution. These rates probe sensitivity to clock mismatch. They do not identify the console rate.
- `steady` assigns each compressed image a 60 Hz deadline. `jitter` delays compressed input by a repeating 0–6 ms sequence. `burst` delays one image by 14 ms every 30 sources, aiming for a 2.7 ms pair. `staggered` mixes regularly spaced frames with close pairs on a repeating 20-frame pattern. `paired` alternates 12 ms and 0 ms of delay for approximately 28.7 and 4.7 ms interarrival intervals. This is a synthetic stress case. The lab borrows the replay fixture’s indexed units on a serial queue. A single Mach deadline per image includes the deliberate delay, measured from a fixed origin. The queue stamps actual arrival just before decode. `maxSourceLatenessMS` includes deliberate delay against the selected nominal rate. `maxProfileErrorMS` reports the largest absolute error against the requested pattern, relative to the first measured arrival. Inspect both and `inputIntervalMS` before accepting results. The lab requests a user-interactive input queue and latency-critical activity to reduce timer coalescing. This can affect power and scheduling. Ordinary app replay uses its own pacing and process activity.

## Picture spacing on a 30-in-60 stream

A [per-picture trace of Build 15](../../Docs/BENCHMARKS.md#per-picture-trace-of-build-15--2327-to-2331) showed a stream that arrives at 59.94 pictures a second and carries 30 new ones: each new picture is followed by a small refinement that costs half the GPU time and arrives sooner. On the fast display path, a refinement that went on screen two steps after its picture cost the next new picture its slot. `spacing.sh` reproduces that input offline and compares ways to keep new pictures 8 display steps apart. Nothing here changes the app, which still presents on arrival.

### Input

`python3 Scripts/fixture.py .build/repeat30.hevc --repeat30` writes the clip in the same form as the other HDR fixtures. Even pictures are the full-field scroll of the motion clip, one step per pair. Each odd picture repeats the one before it with luma rows 480 to 599 lifted by 24 codes. A constant quantizer of 44 puts the sizes in the live range. The generator fails unless every odd picture is at most half of both neighbours. With FFmpeg 9.1 and its x265, SHA-256 `29ab4137d912e8dbdb8759cbaf2c4f290d5599741098db309126b33bf2b6cb3f`:

| | Bytes, smallest to largest | Median | Live, 16 to 67 s of the trace |
| --- | ---: | ---: | ---: |
| New pictures (58) | 22,088 to 32,591 | 29,220 | median 19,970 |
| Refinements (60) | 146 to 2,649 | 1,550 | median 1,940 |
| Keyframes at 0 and 60 | 131,252 and 146,110 | | none in steady play |

Decoded with FFmpeg and compared on the renderer's 16×8 luma tiles, every new picture changed all 16,200 tiles. A refinement changed 7 to 54% of them, median 15%, which grows to a median 33% of tiles with work after the renderer widens the mask. The encoder also refines detail outside the lifted rows, so the share varies. GPU time per class has not been measured on this clip. Each visit reports it: compare with 9.1 ms and 4.0 ms live. `--motion` remains the control in which every picture is new.

The `live5994` profile delivers pictures at 59.94 a second with 18.94 ms into each new picture and 14.43 ms into each refinement, SD 1.00 and 0.99 ms. The jitter is a fixed function of the picture index, so every visit sees the same arrivals. It has no stalls. `steady5994` is the regular control.

### Arms

| Arm | Lab mode | Behaviour |
| --- | --- | --- |
| `immediate` | `Playback arrival` | Present on arrival. This is the app. |
| `hold-small` | `Playback hold-small 12.5` | Before a small picture only, require the picture on screen to have been there 12.5 ms. New pictures present on arrival. |
| `hold-all` | `Playback hold-all 12.5` | The same minimum before every picture. |
| `dense` | `Advanced arrival` | Reconstruct every tile of every picture, present on arrival. |
| `timedK` | `Playback timed K` | `present(_:atTime:)` at the picture's source time plus K ms. |

A picture is small when it is at most half the encoded size of the picture before it. A keyframe is large, and the picture after it is compared with the last ordinary large picture. Run over the live trace, this rule agreed with "smaller than both neighbours" on 2,798 of 2,803 pictures and never called a new picture small. Each visit reports how often it fired and how many pictures were held. On `repeat30` it fires on all 1,560 refinements, on `motion` never.

The source time for `timed` comes from a clock fitted to the arrivals of large pictures only, using arrivals up to the picture being drawn: a running mean over the first twenty, then gains of 0.05 on phase and 0.00128 on period. A refinement's source time is one period after its picture's. `targeted` and `lateTargets` count as for `target`.

### Running it

`LUMADECK_BENCHMARK=1 Experiments/Presentation/spacing.sh [profile] [clip] [arms]` defaults to `live5994 repeat30` and all seven arms with K of 16, 17 and 18. It builds, runs both self-tests, takes one idle preflight and visits every arm twice in mirrored order under one lock, fullscreen, with no badge and no HUD. A visit warms up for 120 pictures and measures 3,120, of which 1,560 are new. Allow about a minute a visit: 16 minutes for the default series, 5 for `"immediate hold-small"`. Leave the pointer alone: a visible pointer is the leading suspect for the slow display path. The lab samples its position once a second and prints any movement with the visit.

Each visit writes one row per picture to `.build/spacing/<UTC time>/NN-arm.csv`: encoded size, keyframe, class, arrival, decode, submit, GPU start and end, presented time from the drawable's presented handler, the requested time for `timed`, whether it was held, drawable wait and outcome (shown, skipped, replaced, replaced after a wait, rejected). Warm-up rows are marked and left out of every number. Any other lab run writes the same record when `LUMADECK_LAB_RECORD` names a file. `python3 -B Experiments/Presentation/spacing.py <directory>` reprints the summary, and `--test` checks it against synthetic records.

### Reading it

- **New to new** classifies the on-screen interval between consecutive large pictures against the source gap in display steps: exact, one step off, two or more, or not both shown. All four share one denominator. At 59.94 Hz two source periods are 33.367 ms and 8 steps are 33.333 ms, so about one interval in 125 has to be 9 steps. The ceiling is near 99%.
- **Refinement on screen N steps after** repeats the live finding. Live, the next new picture was never exact after 2 steps (480 cases) and exact in 89% after 3 (1,033).
- **Arrival to screen** and **GPU** are given for new pictures and refinements separately, with mean and p90, and mean and SD.
- **Timing signature** gives the share of on-screen intervals that are an odd number of steps, and the p10 and median from GPU end to screen. Live, the fast path gave 81% odd and a median of 6.6 ms, the slow path 0% and 20.3 ms. A visit is invalid for comparison when any 2 s window of new pictures has a median of 13 ms or more from ready to screen, or when every interval in the visit is an even number of steps. Ready is GPU end, or the requested time on `timed` if later. This is a signature from timestamps, never proof of direct presentation. How the slow path treats a timed present has not been observed, so read a `timed` visit's odd-step share before trusting it. On `steady5994` with `motion` nearly every interval is 4 steps on either path and only the GPU end to screen part discriminates.
- Headroom, Low Power Mode, thermal state and pointer movement are sampled once a second and printed with each visit.

Run over the live trace's fast section, the same summary gives 61.1% exact, 0% after 2 steps and 88.9% after 3, and marks the slow section invalid.

### What a result would mean

- `immediate` near the live numbers (58 to 61% exact, the split between 2 and 3 steps): the lab reproduces the mechanism and the other arms can be read. If it does not, stop. Nothing below transfers to the app.
- `hold-small` raises the exact share and new pictures are no later: holding the refinement is enough. Refinements should be later by up to a step. That is the cost.
- `hold-all` matches `hold-small`: the size rule adds nothing in the lab. It is still needed if `hold-all` delays new pictures.
- `dense` raises the exact share: the early refinement comes from its shorter GPU time, and the price is GPU work on every picture.
- `timedK` is expected to give the most regular spacing, and it moves every new picture to K ms after its source time. The smallest K without late targets is the candidate. A K that raises new-picture latency fails the stop condition however regular it is.
- With `steady5994` the arrival alternation is removed and the GPU-time alternation remains. With `motion` every picture is new, the GPU-time alternation is removed, and exact means 4 steps between consecutive pictures.

### Stop conditions

An arm is rejected if the mean or the p90 of arrival to screen for new pictures rises against `immediate`, or if replaced or skipped pictures rise. Arms are pooled over their two visits. A rise no larger than the difference between the two `immediate` visits is printed as within immediate's own spread: it cannot be told from run-to-run variation, and it is not a pass. An invalid visit removes its arm from the comparison, and an invalid `immediate` removes all verdicts.

Not covered: stalls and the 50 ms hitches of the live stream, real network jitter, the slow display path, sound, input, power and heat over a session. The clip has a keyframe every 60 pictures and live play has none. A result here ranks candidates for a live check. It does not accept one.

## Reading results

Divide `presented` and every deadline count by **due**, including replaced, rejected and skipped sources. Incomplete callback drains and GPU failures invalidate a run. `withinOnePeriod`, `within25ms` and `withinTwoPeriods` use each actual compressed arrival. `scheduledOnePeriod`, `scheduled25ms` and `scheduledTwoPeriods` use the nominal source clock. One- and two-period budgets follow that rate. The 25 ms budget stays fixed. Neither timeline includes network, game or input.

For completed frames, `drawableWaitMS` measures time inside `nextDrawable()`, including a zero when a new picture uses a previously acquired target. `replacedDrawableWaitMS` reports positive waits separately when a newer picture superseded the current one after acquisition. Mailbox replacements before acquisition contribute to neither histogram. For frames with a positive interval, `gpuEndToDisplayMS` measures the time from GPU completion to actual presentation. Inspect the sample counts. Compute root mean square deviation from a 60 fps cadence as `sqrt(intervalMS.variance + (intervalMS.mean - 1000/60)^2)` in ms. This includes both fast and slow intervals and is less sensitive to rounding near 25 ms.

The `displayGrid120Hz` and `postGPUGrid120Hz` fields group positive intervals within 0.5 ms of one, two, three, four or at least five ideal 120 Hz periods. `offGrid` includes the rest. The overlapping `over26ms` counter distinguishes longer stalls from small variations around 25 ms. Check totals against the corresponding interval sample counts. These bins cannot identify a panel refresh rate or prove fixed refresh.

Compare delivery (goal ≥99.5%) and `within25ms` (≥99%) alongside `latencyMS` for displayed images and `intervalMS` between them. Reject a persistent extra frame of latency. Percentiles are 0.125 ms upper bin edges. Variance is population variance. Validate stable refresh independently before interpreting gaps. Display-link callback counts do not establish refresh rate.

Load samples and callbacks span the first to last measured arrivals. CPU cores used equal process CPU seconds divided by elapsed sample time. Peak RSS includes setup. GPU utilization is system-wide and may be unavailable. Sampling on the main loop can affect link timing. This short screen test cannot establish thermal stability.
