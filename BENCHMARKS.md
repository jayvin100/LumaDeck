# Performance record

## Boundaries

Report synthetic kernel time, complete offscreen rendering, hardware decoding, actual presentation, live gameplay and sustained thermal testing as separate outcomes. The app requests a 1080p stream. Upscaling it does not create a native 4K source.

For qualification, aim for 60 genuine source frames per second, 99% of all due frames on time, and complete rendering below 13 ms at p95. Establish one fixed display schedule and count every due source frame in the denominator, including missing presentations. The production app records actual presentation times and a 25 ms cadence-gap proxy. Neither that proxy nor the fraction of received frames presented is a deadline measurement. Arrival-to-display omits controller, game, capture, encode and earlier network time. The separate [presentation experiment](Experiments/Presentation/README.md) scores every generated source against fixed synthetic deadlines.

## Protocol

1. Check the Mac is available, connected to AC and at nominal thermal pressure. Keep display, brightness, Low Power Mode, power source, output dimensions, stream parameters, content and app version consistent. Pause competing builds and GPU work. Never terminate unrelated processes. Do not benchmark over a live game.
2. Build and validate first. Make one fixture, record its SHA-256 and retain it for all trials. Run one candidate at a time. Keep run output in ignored storage. `Scripts/idle-gate.swift` holds an advisory lock, checks for competing jobs, verifies AC and normal power mode and requires 30 consecutive one-second intervals at ≥90% CPU idle, ≤10% AGX device utilization and nominal thermal pressure. Missing data or a 120-sample timeout cancels a run. It does not control brightness or catch every job that starts later.
3. Use the commands below. They are opt-in and run preflight after preparation. Warm up and cool down between candidates. Repeat in balanced orders before selecting a winner. Record occupancy, thermal state, variance and output quality along with times. Recheck after OS or toolchain changes.
4. Use the device's reported workload and categorical pressure separately. Do not infer power in watts, degrees Celsius or throttling from them. Where an approved consistent sensor is unavailable, leave those fields open.
5. For the best validated paths, run matched 30–60 minute trials and a multi-hour candidate. Verify memory, audio gaps, pacing and actual presentation under saturation. Include blind motion review before concluding perceptual parity.

```sh
Scripts/fixture.sh
LUMADECK_BENCHMARK=1 Scripts/neural.sh bench
LUMADECK_BENCHMARK=1 Experiments/Pipeline/run.sh bench Spatial
LUMADECK_BENCHMARK=1 Experiments/Pipeline/run.sh bench Advanced
LUMADECK_BENCHMARK=1 Experiments/Apple/run.sh bench-ml 16 cpu-ane fp16
LUMADECK_BENCHMARK=1 Experiments/Apple/run.sh bench-fx
Experiments/Reuse/run.sh --time
LUMADECK_BENCHMARK=1 Experiments/Presentation/run.sh compare
```

For a short **cold windowed** presentation sample only, run the following after packaging. This opens a window and bypasses registration. It includes startup and drain effects and does not qualify fullscreen performance.

```sh
LUMADECK_BENCHMARK=1 Scripts/idle-gate.swift -- .build/LumaDeck.app/Contents/MacOS/LumaDeck --measure .build/fixture.hevc Spatial
```

## 2026-12-13 initial investigation

Apple M4 Pro, 12 CPU cores, 16 GPU cores, 24 GiB unified memory, Metal 4, built-in XDR panel 3024×1964, macOS 27.2.1 (26B131), Xcode 27.2 (27B52), SDK 27.2, Swift 6.4.2. AC power, Low Power Mode off during preflight. No intentional brightness adjustments. Automatic brightness and power draw were not instrumented. Results are preliminary.

### Spatial luma microbenchmark

Three back-to-back repetitions with independent 12-command warmups and 120 measured command buffers each. The input was a resident synthetic 1920×1080 R16Unorm packed luma texture. The six-dispatch result was 3840×2160 R16Float. The 30-second preflight observed CPU idle ≥94%, GPU ≤5%, and nominal thermal pressure. Values are nearest-rank GPU milliseconds and population variance.

| Trial | p50 | p90 | p95 | p99 | Variance ms² |
| --- | ---: | ---: | ---: | ---: | ---: |
| 1 | 2.4005 | 2.4053 | 2.4060 | 2.6847 | 0.0027 |
| 2 | 2.4025 | 2.4071 | 2.4155 | 2.6888 | 0.0022 |
| 3 | 2.4015 | 2.4060 | 2.4103 | 2.6871 | 0.0030 |

The next gate stopped the Advanced microbenchmark. Background CPU and GPU activity prevented an uninterrupted idle window. No timing was recorded for Advanced or FP32 in that invocation. Do not compare these luma-only values to earlier whole-renderer numbers.

### Packaged app launch checks

Build 2 passed the offline functional criteria in [TESTING.md](TESTING.md). Each fresh process decoded 120 of 120 Main10 frames in a standard window. Direct submitted and completed 119 and presented 118. Spatial submitted and completed 119 and presented 117. Advanced submitted and completed 118 and presented 117. The missing presentations consisted of one or two latest-frame replacements and one or two skipped drawables per run. All modes had cadence gaps. No failed or rejected frames were recorded. There was no controlled idle interval before these functional runs. These counts include startup and do not demonstrate the target on-time presentation rate.

The independent offscreen checks require the generated fixture's BT.2020 primaries, BT.2020 matrix, PQ transfer, 10-bit limited-range surfaces, full clean aperture and exact HDR10 mastering and light-level bytes. In the first build, both static blocks were absent from the compositor despite correct bitstream data. Build 2 snapshots in-band SEI when VideoToolbox does not expose those blocks. The check then passed on every frame in each fixed mode.

### Complete offscreen rendering screen

The first offscreen preflight expired during unrelated workloads. A later serialized retry passed for both candidates. Advanced ran first, then Spatial, using the same fixture and unchanged display settings. Each had a separate gate. CPU idle was at least 93% and GPU at most 5% for Advanced, then at least 92% and at most 10% for Spatial. Both started at nominal thermal pressure, AC and normal power mode. Background activity during the samples was not independently traced.

The [offscreen lab](Experiments/Pipeline/README.md) warmed up for 120 frames and measured three contiguous 120-frame blocks per mode using the hardware-decoded fixture. The private RGBA16Float target is 3024×1964 with a 3024×1701 viewport. All 480 frames in each run passed the metadata checks. Times below are in ms. Quantiles use 0.125 ms upper bin edges. The last column includes decode, queue scheduling, GPU work and the host-side wait. It excludes system tone mapping, presentation and input.

| Mode | Block | GPU p50 | p90 | p95 | p99 | GPU variance ms² | Arrival to wait return p95 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| Advanced | 1 | 9.000 | 9.125 | 9.375 | 9.375 | 0.016 | 12.375 |
| Advanced | 2 | 9.000 | 9.125 | 9.250 | 9.375 | 0.014 | 12.750 |
| Advanced | 3 | 9.000 | 9.250 | 9.375 | 9.375 | 0.018 | 12.625 |
| Spatial | 1 | 6.500 | 8.625 | 9.250 | 10.375 | 1.802 | 11.750 |
| Spatial | 2 | 6.875 | 8.875 | 11.000 | 12.625 | 2.269 | 14.125 |
| Spatial | 3 | 6.250 | 8.375 | 9.625 | 11.125 | 2.022 | 12.750 |

Advanced stayed below the 13 ms GPU p95 screening goal in this short offscreen run. Spatial had lower medians and higher variance. The cause is unverified. The order was fixed, trial blocks were contiguous, and each candidate had only six measured seconds. These results warrant longer balanced trials. There is no sustained quality, power, thermal or live gameplay winner.

### Installed release and coordinated live check

Build 3 passed all three offline launch checks from the installed bundle. Direct and Spatial each displayed 118 of 120 pictures, and Advanced displayed 116. All three decoded every frame, replaced one before submission and completed all 119 submitted images. Each had five presentation intervals above 25 ms. A fresh rebuild produced an identical executable. The second pass displayed 118, 117 and 116 frames respectively, with 12, 16 and 16 intervals over 25 ms. These are cold functional checks in a standard window without an idle gate. Similar presentation counts can hide very different pacing.

One owner-coordinated run from the installed executable confirmed a matching standby response, wake, connection, hardware-decoded HEVC at 1920×1080 with P010 and PQ, actual presentations and PCM callbacks. One early audio underrun was observed. No further increase appeared by the last sample. The intentional quit handler requested rest, which a new targeted check confirmed. No gameplay input was sent. The test disabled automatic fullscreen and ran for only 12 connected timer ticks. It cannot establish audible quality, input response, live throughput or stability. The ordinary GUI launch still requires verification after resolving Local Network access.

### Isolated alternatives

The MetalFX Spatial preflight passed with CPU idle ≥91%, GPU ≤9%, AC, normal power mode and nominal thermal state. With resident linear RGBA16Float data at 1920×1080 and a 3024×1701 destination, a validation pass and 12 warmups preceded 120 measured commands. GPU scaler time was 0.951 ms median, 1.072 ms p90, 1.093 ms p95 and 1.731 ms p99. Sample variance was 0.0272 ms². This single trial excludes P010 conversion, GPU transfers into this format, final composition and presentation. It cannot be compared directly to the neural luma or offscreen numbers.

The first full-size FP16 16-channel Core ML CPU/ANE attempt and the first 1080p exact reuse timing both failed the 120-sample idle gate. No predictions or comparisons were timed in those attempts.

### Actual presentation

The separate [display trial](Experiments/Presentation/README.md) passed callback reconciliation at 3024×1964 for Spatial arrival, Spatial gated by CADisplayLink, and Advanced arrival. Each correctness run excluded the first 120 frames and checked the following 120. A deterministic test covers lateness relative to the fixed 60 Hz clock, warmup, skips and replacement.

The first timed series failed its initial 120-sample preflight. Reported GPU utilization often held at 11% versus the 10% ceiling. It also exceeded 30% intermittently. A separate retry after the release check failed preflight again with both GPU contention and busy jobs. No timed run started. This provides no evidence in favor of a scheduling strategy.
