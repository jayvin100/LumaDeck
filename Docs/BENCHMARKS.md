# Performance record

## Boundaries

Report synthetic kernel time, complete offscreen rendering, hardware decoding, actual presentation, live gameplay and sustained thermal testing as separate outcomes. The app requests a 1080p stream. Upscaling it does not create a native 4K source.

For qualification, aim for 60 genuine source frames per second, 99% of all due frames on time, and complete rendering below 13 ms at p95 as a minimum service level. The more ambitious 2× engineering goal is ≤4.75 ms p95 with comparable quality on mixed and moving inputs. Establish one fixed display schedule and count every due source frame in the denominator, including missing presentations. The production app records actual presentation times and a 25 ms cadence-gap proxy. Neither that proxy nor the fraction of received frames presented is a deadline measurement. Arrival-to-display omits controller, game, capture, encode and earlier network time. The separate [presentation experiment](../Experiments/Presentation/README.md) scores every generated source against fixed synthetic deadlines.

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
LUMADECK_BENCHMARK=1 Scripts/idle-gate.swift -- .build/LumaDeck.app/Contents/MacOS/LumaDeck --measure .build/fixture.hevc Playback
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

The [offscreen lab](../Experiments/Pipeline/README.md) warmed up for 120 frames and measured three contiguous 120-frame blocks per mode using the hardware-decoded fixture. The private RGBA16Float target is 3024×1964 with a 3024×1701 viewport. All 480 frames in each run passed the metadata checks. Times below are in ms. Quantiles use 0.125 ms upper bin edges. The last column includes decode, queue scheduling, GPU work and the host-side wait. It excludes system tone mapping, presentation and input.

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

The separate [display trial](../Experiments/Presentation/README.md) passed callback reconciliation at 3024×1964 for Spatial arrival, Spatial gated by CADisplayLink, and Advanced arrival. Each correctness run excluded the first 120 frames and checked the following 120. A deterministic test covers lateness relative to the fixed 60 Hz clock, warmup, skips and replacement.

The first timed series failed its initial 120-sample preflight. Reported GPU utilization often held at 11% versus the 10% ceiling. It also exceeded 30% intermittently. A separate retry after the release check failed preflight again with both GPU contention and busy jobs. No timed run started. This provides no evidence in favor of a scheduling strategy.

## 2026-12-13 · One playback profile and the 2× goal

Use the dense 16-channel renderer as a control for the current native client. This isolates changes to reconstruction. There is no matched timing for the earlier Qt client. Halving GPU time is distinct from halving button-to-photon latency or energy consumption.

A full 1920×1080 frame has 2,073,600 luma inputs. Per input there are 400 extraction weights applied, 9,216 mapping weights (4 × 9 × 16 × 16), 256 residual projection weights and 576 reconstruction weights. This gives 10,448 weighted multiply-accumulates per input, about 21.66 billion per frame. Mapping accounts for 88.2% of that arithmetic. Its actual share of GPU time is unknown. A 2×2 Winograd output block replaces 36 direct mapping products per channel pair with 16 transformed products, plus transforms, storage and synchronization. Even proportional time scaling of weighted products alone would yield only 10,448 / (1,232 + 4,096) ≈ 1.96×. This is a workload calculation, not a hardware speed limit.

### Paired offscreen comparison

Reproduce with `LUMADECK_BENCHMARK=1 Experiments/Pipeline/compare.sh`. One preflight covered a serial forward and reverse sequence. CPU idle ≥92%, GPU ≤8%, nominal thermal pressure, AC, Low Power Mode off. No intentional brightness changes. Each fresh process used one 120-picture warmup and three measured blocks of 120 images. Each cell combines two visits, 720 measured frames total. All 5,760 pictures including warmup passed the HDR metadata gates. Loads during this short run were not continuously traced. This is screening without a separate cooldown between cells. The earlier attempted control comparison stopped at preflight.

Both inputs are generated 1080p60 Main10 PQ. Mixed is the original fixture with moving detail, static regions and repeated source ticks. Motion is the new nine-band scrolling stress fixture with changing chroma on every source tick, SHA-256 `1195b9859b48af3367b43862c1583e022f881b3776bbdbb861d65c7a4db6c8c8`. Neither represents measured gameplay. The 3024×1964 output and geometry are unchanged. Means are over equal-sized blocks. The four percentile columns give the median of six block percentiles in GPU milliseconds, using 0.125 ms bins. They are not pooled frame percentiles.

| Source | Implementation | Mean | p50 | p90 | p95 | p99 | Range of block p95 |
| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Mixed | Dense control | 9.023 | 9.000 | 9.438 | 9.500 | 9.625 | 9.500–9.875 |
| Mixed | Exact selective | 5.731 | 6.438 | 8.188 | 8.688 | 10.750 | 8.000–9.250 |
| Mixed | Dense Winograd 2×2 | 7.339 | 7.250 | 7.938 | 8.438 | 8.875 | 7.750–9.125 |
| Motion | Dense control | 9.139 | 9.125 | 9.625 | 9.625 | 9.625 | 9.625–10.125 |
| Motion | Exact selective | 9.104 | 9.125 | 9.625 | 9.625 | 9.750 | 9.500–9.625 |
| Motion | Dense Winograd 2×2 | 7.539 | 7.250 | 8.250 | 8.563 | 9.313 | 8.000–10.875 |

Selective work cut mean time on the mixed test by 36.5% (1.57×). Median block p95 fell 8.6%, while median block p99 rose and one block reached 13.25 ms at p99. The motion p95 was unchanged. Dense Winograd improved median block p95 on both inputs but had a 10.875 ms motion outlier at block p95. No variant has shown 2× at p95. A separate retry of the full-resolution Core ML CPU/ANE benchmark failed preflight. No placement or efficiency conclusion follows.

### Combined transforms and reuse

`LUMADECK_BENCHMARK=1 Experiments/Dense/run.sh bench` reproduces the comparison. An initial attempt failed preflight. The retry passed at CPU idle ≥93%, GPU ≤7%, nominal, AC and Low Power Mode off. The same six-block protocol used the widened masks. Every picture passed the format and metadata checks. Aggregate GPU times in ms follow.

| Source | Implementation | Mean | Median block p95 | Median block p99 | Range of block p95 |
| --- | --- | ---: | ---: | ---: | ---: |
| Mixed | Dense control | 9.012 | 9.500 | 9.625 | 9.375–9.625 |
| Mixed | Selective Winograd 2×2 | 5.691 | 8.688 | 12.000 | 8.250–9.500 |
| Mixed | Selective Winograd 4×4, FP32 dots | 7.856 | 10.438 | 10.813 | 10.375–10.625 |
| Motion | Dense control | 9.064 | 9.625 | 9.625 | 9.625–9.625 |
| Motion | Selective Winograd 2×2 | 7.658 | 9.125 | 9.938 | 8.500–11.375 |
| Motion | Selective Winograd 4×4, FP32 dots | 20.278 | 20.750 | 21.000 | 20.625–22.625 |

Stop both implementations here. The 4×4 transform exceeded a 60 Hz frame period even at median on motion. The 2×2 transform needed different rounding and missed the speed target. The lower-precision 4×4 prototype failed the small checkerboard maximum error test at 0.016113 against a 0.015 limit.

The separate `Experiments/Dense/run.sh accuracy` test checks every enlarged luma value on both 120-picture clips. The three selective renderers were bit-identical to their respective full recalculations after expanding the transformed dependency masks. The initial 4×4 run with the direct mask failed on frame two. The table measures deviation from direct FP32 arithmetic with FP16 maps on a normalized luma scale. The first number is the worst frame RMSE, the second is the worst pixel error.

| Renderer | Mixed | Motion |
| --- | ---: | ---: |
| Playback | 0.000534 / 0.007324 | 0.000889 / 0.010193 |
| Winograd 2×2 | 0.000284 / 0.003906 | 0.000454 / 0.007324 |
| Winograd 4×4 | 0.000285 / 0.009766 | 0.000475 / 0.012695 |

### Full-size Core ML

A further idle-gated run of `LUMADECK_BENCHMARK=1 Experiments/Apple/run.sh bench-ml 16 cpu-ane fp16` passed with CPU idle ≥92%, GPU ≤6%, nominal, AC and Low Power Mode off. With a resident 1920×1080 FP16 array, the intact 16-channel model took 23.132 / 23.340 / 23.605 / 24.148 ms wall time at p50 / p90 / p95 / p99 over 120 predictions after warmup. A CPU/ANE policy allowed CPU fallback. All 20 layers preferred ANE in the plan and no runtime placement trace was taken. This implementation exceeds 16.67 ms before adding extraction, synchronization with the renderer and final output. Hold it. This result cannot establish the latency of another model or an IOSurface-backed implementation.

### Matched complete engines, pooled samples

Reproduce with `LUMADECK_BENCHMARK=1 Experiments/Pipeline/engines.sh >.build/engines.log 2>&1`, then `python3 Experiments/Pipeline/summarize.py .build/engines.log`. The 16 processes ran sequentially in opposing orders. Preflight passed with CPU idle ≥92%, GPU ≤9%, nominal thermal pressure, AC, Low Power Mode off. After 120 warmup images per visit, each row pools 720 timed images from two independent process launches. Nearest-rank percentiles use unbinned samples in ms. All 7,680 pictures including warmup passed both HDR metadata checks. The two synthetic streams averaged about 5.46 and 138.65 Mb/s respectively over two seconds. Neither is a 40 Mb/s gameplay sample.

| Source | Renderer | GPU mean | GPU p95 | GPU p99 | GPU max | Input to wait p95 | Wait >16.67 ms |
| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Mixed | Dense reference | 9.033 | 9.551 | 10.011 | 10.716 | 12.599 | 1 |
| Mixed | Exact reuse | 5.607 | 8.933 | 11.849 | 17.753 | 11.911 | 7 |
| Mixed | MetalFX HDR | 3.796 | 5.506 | 5.754 | 5.883 | 8.530 | 0 |
| Mixed | Direct conversion | 0.634 | 1.217 | 2.567 | 2.819 | 4.415 | 0 |
| Motion | Dense reference | 8.989 | 9.071 | 9.105 | 9.575 | 13.785 | 11 |
| Motion | Exact reuse | 9.114 | 9.683 | 10.326 | 11.260 | 14.407 | 10 |
| Motion | MetalFX HDR | 3.994 | 5.776 | 6.040 | 6.250 | 10.232 | 0 |
| Motion | Direct conversion | 0.685 | 1.853 | 2.601 | 2.933 | 6.486 | 0 |

The first picture following the still tail of the mixed fixture had the largest GPU duration in **all six** 120-frame reuse blocks (13.10–17.75 ms). Six of seven waits above one period occurred there. On motion, all long waits for both neural paths were at source positions 0 and 60, the keyframe positions. This identifies transitions to investigate. GPU clock, power state and cause remain unknown. The new series shows a 6.7% motion p95 regression for selective work and an 18.4% mixed p99 regression. Repeat before extrapolating. Keep all timing series, including earlier more favorable ones.

MetalFX achieved 2.38× and 2.25× on GPU mean, but **1.73× and 1.57× on GPU p95**. Direct conversion alone cleared 4.75 ms. Neither proves equal quality. The separate [appearance check](../Experiments/Pipeline/README.md) compared 120 complete 3024×1701 pictures per clip against dense at the same geometry. All RGB components were finite and no negative candidate components were observed.

| Source | Renderer | RGB RMSE in 10-bit PQ steps | Peak difference | Pixels with any channel >4 steps apart |
| --- | --- | ---: | ---: | ---: |
| Both | Exact reuse | 0 | 0 | 0% |
| Mixed | MetalFX HDR | 62.77 | 575.44 | 31.92% |
| Motion | MetalFX HDR | 106.60 | 606.41 | 89.46% |
| Mixed | Direct conversion | 72.49 | 538.34 | 31.11% |
| Motion | Direct conversion | 121.36 | 566.05 | 85.86% |

The comparison includes deliberately extreme one-pixel patterns. It measures departure from the full neural renderer. A high-resolution source and blind motion evaluation are needed to judge which appearance is preferable.

### Build 4 screen delivery and installation

Untimed checks on the 3024×1964 drawable passed accounting on both clips using both immediate submission and display-link gating. The first balanced warm timing attempt was blocked after 120 idle samples, with GPU activity often at 11% against a 10% ceiling.

The signed package and the installed app were also exercised by cold, windowed smoke launches. These launches were functional checks with no idle qualification. They bypass registration, include startup and run for just two seconds. All 120 pictures were received and decoded on each launch. Every submission completed. None was rejected or failed.

| Build 4 launch | Presented | Replaced | Skipped | Gaps over 25 ms |
| --- | ---: | ---: | ---: | ---: |
| Packaged, mixed | 117 | 2 | 1 | 18 |
| Installed, mixed | 115 | 2 | 3 | 17 |
| Installed, motion | 117 | 2 | 1 | 12 |

Installed playback still requires qualification for smoothness. The counts do not identify the cause of each missed presentation and do not show what the console delivered. The install verification also compared the binary byte-for-byte, checked the signature, checked the single model and confirmed all obsolete renderer arguments exit before any registration access.

### Single-pass reconstruction

The [cubic experiment](../Experiments/Pipeline/README.md) evaluates Catmull–Rom interpolation with local extrema clamping on both luma and chroma directly in the output pass. Against the dense reference, mixed and motion RGB RMSE were 56.91 and 95.18 PQ steps respectively. Peaks were 438.35 and 487.50. The fraction of pixels with any channel differing by over four steps was 31.07% and 85.58%. All 240 frames passed the metadata checks. This is closer than the tested MetalFX path by RMSE but still a material change. Two timing preflights failed after 120 samples each. GPU utilization frequently held at 11%. No cubic timing was recorded. A further screen comparison queued after the second preflight did not start.

## Build 5 · reconstruction accuracy

A coordinated ordinary launch confirmed visible gameplay and working controls. The owner noticed audio and video issues. The one-minute report saved, despite the countdown being hard to find. The idle preflight did not pass before play. This was a functional check. Personal results and footage stay outside Git.

### Independent high-resolution comparison

[Protocol and commands](../Experiments/Challengers/README.md). The generated Main10 PQ reference stream contained 120 frames at 41.575 Mb/s, SHA-256 `02038a5067788ae77e3ffc403468872d3d74c036f97c32961f00a8fbb4a5a061`. The ordered 20 original RGB images hashed to `6bf7d63fe3b33917f565cb633d49e1eb46274c3e70fbcfb8b421ad4ac802bb27`. The comparator checks both digests before publishing an aggregate. Replay and both metadata blocks passed for all eight methods. The three new candidates and playback each passed on all three clips. Selective playback matched dense luma bit for bit on all 360 images.

Errors in 10-bit PQ steps against original RGB before downsampling and encoding. Each row pools 102,876,480 picture pixels including 13,138,915 edge pixels and 317,624 highlight pixels. The HUD region has 1,021,440 pixels. Last column is the average absolute change in frame RMSE across 18 sampled pairs within shots. It cannot establish shimmer or motion quality.

| Method | RGB RMSE | MAE | Edge RMSE | HUD RMSE | Highlight RMSE | Change |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Dense and playback, individually | 22.335 | 8.351 | 59.822 | 69.882 | 16.023 | 0.425 |
| Hybrid | 23.391 | 8.710 | 62.600 | 69.882 | 17.752 | 0.630 |
| Packed | 23.705 | 8.859 | 63.129 | 72.090 | 16.125 | 0.427 |
| Directional | 24.287 | 8.958 | 64.708 | 72.458 | 15.955 | 0.424 |
| Cubic | 25.359 | 9.282 | 67.866 | 71.614 | 19.296 | 0.414 |
| MetalFX | 26.100 | 10.086 | 68.133 | 79.730 | 18.988 | 0.423 |
| Direct | 26.295 | 9.702 | 70.382 | 72.356 | 25.262 | 0.396 |

The fixed playback path had the lowest overall error here. Hybrid changed the HUD result very little but had larger differences between sampled frames. Directional had the lowest highlight error. None of these results establishes a perceptual ranking across games.

### Training and implementation checks

- Packed weights SHA-256 `86e6b63359bed78dce9e2f666bc1d61e863087b983df5bda67f6b3ebc3017a90` after 3,000 steps. Held-out NumPy luma RMSE against the teacher was 0.007785, 0.012448, 0.021207 and 0.011141. Peak error was 0.296445. The separate Metal implementation check against NumPy had worst phase RMSE 0.001609, peak 0.006836 and exact flat-field agreement.
- Directional filters SHA-256 `a433551637516758a81136be513201f636570dab4fc719e4f8ab7d35b149e73d`. The held-out CPU comparison pooled 589,824 samples. RMSE was 0.013546 against the teacher, compared with 0.030177 for bilinear. Peak error was 0.234863.
- Hybrid matched its own full recalculation on 14 synthetic checks. It can preserve a partly cubic result when a pan stops on a repeated image.

### Distance from the dense renderer

Per-channel RGB RMSE in PQ codes, comparing final composition against the native dense renderer over 120 decoded frames per clip. No negative RGB components occurred for these candidates. The moving stress patterns produced much larger departures than the separate wind-farm scene. Renderer agreement and error against original RGB answer different questions.

| Candidate | Mixed | Scrolling | Wind farm |
| --- | ---: | ---: | ---: |
| Directional | 26.440 | 44.464 | 7.652 |
| Packed | 34.885 | 58.616 | 6.174 |
| Hybrid | 20.617 | 63.583 | 5.922 |

## Build 6 · audio recovery and presentation checks

### Audio

The C harness advances a virtual 48 kHz clock through 60 seconds of stereo PCM. It groups 1, 2 or 3 packets of 480 frames and delays batch number n by (97n) modulo (spread + 1) frames. Spreads are 0, 336 and 672 frames (0, 7 and 14 ms). Hardware pulls are 128, 256 and 512 frames. All 27 combinations use the same generator and production ring functions, without opening an output device. To compare the old source on this checkout run the following commands.

```sh
mkdir -p .build/audio
git show d151f53:Sources/CAudio/Audio.c >.build/audio/b5.c
Experiments/Audio/check.sh --report-only .build/audio/b5.c
Experiments/Audio/check.sh
```

| Metric across the same 27 simulated minutes | Build 5 | Build 6 |
| --- | ---: | ---: |
| Cases with injected silence after the first second | 10 | 0 |
| Underrun episodes including startup | 5,721 | 23 |
| Discarded PCM frames | 1,931,072 | 0 |
| Padded PCM frames including startup | 1,948,832 | 25,184 |
| Padded frames after the first second | 1,906,432 | 0 |
| Worst sampled post-pull queue | 1,760 frames | 2,304 frames |

The initial output time matched in all 27 cases. Seventeen cases still had one or two early underruns in build 6. For groups of two packets with a 7 ms spread and 512-frame pulls, the earlier ring reported 473 underruns and 556,064 discards. The revised ring reported zero of each. A first attempt at increasing prefill alone left recurring trims in some three-packet cases. Counting the current pull before evaluating excess backlog and enforcing a single replenishment interval after a shortage worked better. Peak post-pull occupancy increased from 36.7 to 48 ms in this matrix. This can trade latency for continuity. No conclusion about live sound quality, synchronization, route changes or long-session drift follows from virtual clocks.

### Offline qualification

Build 6 passed 77 XCTest cases, the virtual audio matrix, native model and small Core ML arithmetic checks, MetalFX, 34 GPU equality checks, 19 context cases and full-resolution HDR verification. The final cold windowed smoke test decoded all 120 pictures, presented 117, replaced one after drawable acquisition and skipped two. No failures or rejects. A previous wrapper run was interrupted by an edit to the running script. The complete new script passed from the start.

[Display checks](../Experiments/Presentation/README.md) verified complete callback accounting for playback with young-frame retention on paired bursts, timed submission on jitter, split timed submission on occasional bursts and the packed model with immediate paired input. All used a 3024×1964 drawable. These were untimed checks. None qualifies a frame rate, a scheduling change or a new rendering model.

Three attempts to start the gated five-renderer motion comparison timed out at 120 samples. The Mac never sustained all 30 clean intervals. GPU utilization exceeded 10% repeatedly, and CPU or competing-work checks also failed in some intervals. No timed samples were collected. The gate remains unchanged. Run motion and mixed first, then the wind-farm scene and screen trials on an idle machine. The 2× objective remains open.

## Follow-up · five-renderer motion screen

A subsequent motion preflight passed (CPU idle ≥93%, GPU ≤9%, AC, nominal thermal state, Low Power Mode off). [Challenger protocol](../Experiments/Challengers/README.md) on identical scrolling Main10 input, SHA-256 `1195b9859b48af3367b43862c1583e022f881b3776bbdbb861d65c7a4db6c8c8`. Two opposite-order visits per method, 120 warmup and 360 measured frames per visit. Pooled nearest-rank GPU ms for the complete offscreen command, including composition. The final column counts synthetic arrivals whose CPU wait returned after 16.67 ms. The screen, network and game are absent from this trial.

| Method | Mean | p50 | p90 | p95 | p99 | Max | Visit p95s | Wait p95 | Late waits of 720 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | --- | ---: | ---: |
| Dense 16 | 9.057 | 9.022 | 9.349 | 9.393 | 9.430 | 9.508 | 9.401 / 9.352 | 14.304 | 7 |
| Playback | 9.092 | 9.055 | 9.375 | 9.412 | 9.472 | 9.593 | 9.427 / 9.390 | 14.382 | 9 |
| Directional | 3.480 | 3.330 | 4.509 | 4.685 | 4.845 | 4.923 | 4.698 / 4.653 | 9.010 | 0 |
| Hybrid | 7.243 | 7.093 | 8.215 | 8.614 | 9.653 | 10.950 | 8.549 / 8.624 | 13.552 | 1 |
| Packed | 14.927 | 14.886 | 15.249 | 15.424 | 15.579 | 16.638 | 15.002 / 15.488 | 20.116 | 720 |

Directional crossed the 4.75 ms p95 threshold and narrowly halved p95 vs both reference methods. In the separate high-resolution scene its overall RGB RMSE increased by 8.7% and edge RMSE by 8.2% vs playback. Keep it in the lab. The packed implementation missed the budget despite requiring fewer weighted products. Do not infer performance from arithmetic count. These data establish neither a 2× live improvement nor fidelity parity.

The next mixed-content attempt failed the 120-sample idle gate. No mixed timing was collected on that attempt.

## Build 7 · receiver and playback

### Live observations on build 6

The owner heard crackle or brief dropouts on the Mac speakers and saw uneven motion. A first minute showed uneven input and presentation even with complete delivery and no ring underruns. The last available minute had much longer gaps at the compressed input callback, a burst of replacements, audio starvation and discarded PCM. GPU time also spiked in the tail. The intermediate save had already been overwritten. These were separate workloads without a controlled preflight. The callbacks sit downstream of transport processing. They cannot isolate a network, console or client cause. Private measurements stay local.

### Offline reproduction and verification

[Receiver test](../Experiments/Audio/receiver.c) through the actual linked library, using one-byte markers in place of encoded sound. The original receiver requested concealment for a missing unit even when its copy arrived in the same packet as the next source. Visiting copies first fixed that case. With a newer packet carrying units 4 and 3 followed by an older one carrying 2 and 1, the initial change could still conceal unit 2 while processing unit 1. The final version emitted 1, 2, 3, 4 in order. It passed 32 missing-unit and redundancy combinations including duplicates and rollover, plus the reordered start and the original haptics order. This verifies delivery into the decoder. Audible quality still requires listening.

Build 7 passed 81 XCTest cases including interrupted audio at several pull sizes, transition ramps and bounded save history. The full offline check passed, including the virtual audio matrix, 34 GPU comparisons, 19 context cases and exact full-size luma checks. The cold packaged replay decoded 120, presented 117, replaced two after drawable waits and skipped one, with no failures or rejects. Four additional 3024×1964 runs verified callback accounting for paired minimum-duration playback, split jitter, split timed bursts and directional split paired input. These are functional checks only.

### Paired arrivals on the built-in display

Compared immediate playback with a 13.5 ms minimum presentation interval in ABBA order. Main10 synthetic reference SHA-256 `02038a5067788ae77e3ffc403468872d3d74c036f97c32961f00a8fbb4a5a061`, [paired profile](../Experiments/Presentation/README.md), 120 warmup and 600 measured sources per visit, one idle preflight per block. Reproduce from the repository root after building the lab and generating the reference clip.

```sh
LUMADECK_BENCHMARK=1 Scripts/idle-gate.swift -- /bin/bash -ec '
  for mode in arrival minimum minimum arrival; do
    .build/presentation/present bench Playback "$mode" .build/reference.hevc paired 13.5
  done'
```

Discarded the first block. Its two separate waits and replay rephasing yielded 55.69–55.99 input fps. Nominal source lateness accumulated to 716–772 ms. The lab now includes each deliberate delay in one absolute deadline and measures actual arrival against the requested input pattern. The live player does not use this clock.

The first corrected block passed preflight (CPU idle ≥90%, GPU ≤5%, AC, nominal). The input queue used user-initiated QoS and the usual playback process activity. Both methods presented all 1,200 due frames each. Neither presented a frame within 25 ms of compressed arrival. Two visits per method appear in execution order. Latencies in ms use displayed frames. Each visit has 599 display intervals.

| Schedule | Input fps | Worst profile error ms | Display gaps >25 ms | Mean latency | p95 latency | Within 33.33 ms |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Immediate | 59.900 | 4.677 | 27 | 35.59 | 45.625 | 233 |
| Minimum | 59.900 | 4.733 | 0 | 42.25 | 50.125 | 111 |
| Minimum | 59.901 | 4.514 | 0 | 44.48 | 52.375 | 0 |
| Immediate | 59.903 | 4.178 | 47 | 36.66 | 41.750 | 206 |

Minimum duration held the maximum interval below 16.68 ms in both visits. Mean latency increased by 7.24 ms across visits. Input timing error was large relative to the intended 4.67 ms short spacing. These results describe that imperfect workload only. The first-to-last rate also includes a deliberate 12 ms delay on the last measured input, so the ideal rate for 599 intervals is about 59.93 fps.

The final lab configuration uses a user-interactive input queue and latency-critical process activity. It passed a fresh preflight (CPU idle ≥90%, GPU ≤7%, AC, nominal). The worst error in the paired source pattern stayed below 0.82 ms. Each schedule again presented 1,200 of 1,200. None fell within 25 ms of arrival on this workload.

| Schedule | Input fps | Worst profile error ms | Display gaps >25 ms | Mean latency | p95 latency | Within 33.33 ms |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Immediate | 59.923 | 0.818 | 32 | 33.86 | 42.375 | 292 |
| Minimum | 59.924 | 0.759 | 0 | 42.36 | 48.750 | 0 |
| Minimum | 59.924 | 0.722 | 0 | 43.49 | 50.000 | 0 |
| Immediate | 59.924 | 0.747 | 12 | 33.81 | 36.125 | 300 |

Minimum duration reduced intervals over 25 ms from 44 to zero but increased mean compressed-arrival-to-display time by 9.09 ms. The longest interval with minimum duration was 16.668 ms or less. The second immediate run peaked only slightly above 25 ms, so a strict count alone can exaggerate differences near the boundary. Refresh behavior was not independently locked. Keep minimum duration in the lab. Next compare earlier work submission and limited drawable depth at matched input timing. This short workload establishes neither controller latency nor a live improvement.

### Coordinated live check on build 7

A live minute settled and the previous build 6 result was retained locally. Compressed video and PCM callbacks repeatedly paused at the same time. The longest measured video decode delay was much shorter than the input gaps. Some GPU work exceeded a source period. All received pictures decoded, and the frames that did not reach the display were superseded. Audio ran short repeatedly. Opus concealment was infrequent, every measured decoder call produced PCM and the output unit reported no sample-time jumps. These counters cannot establish audible quality.

The pinned transport handles audio and video on a common receive loop. Both callback timings are downstream of that loop. To separate waiting for new data from local delays, measure time in the wait, receive, handling and queue flush stages. Check packet arrival timing at the OS boundary if available. Keep only aggregates. Do not infer a particular link or a build-to-build speedup from separate flights.

### Follow-up on build 7

The owner reported better sound and motion. The five later live reports all settled and showed high presentation rates. The earlier simultaneous audio and video pauses were absent in those windows. No decoder output misses, Opus concealment or output sample clock jumps were counted. One minute still had brief underruns. The share of received frames shown within 25 ms varied substantially despite consistent GPU p95. Presentation gaps were still frequent. Keep individual results and the owner’s network details out of Git. Sessions had different content and arrival conditions, so these observations cannot isolate a cause or quantify the effect of the build.

## Build 8 · frame spacing

Build 8 passed 83 XCTest cases and the complete offline check. The cold windowed replay decoded 120, presented 116, replaced one and skipped three. It recorded six gaps over 25 ms on adjacent presented pictures whose input spacing was 12–21 ms. These gaps can occur locally. This was a cold run without controlled timing. The packaged binary keeps the original rendering policy. Additional 3024×1964 verification passed on paired input with early reconstruction, two drawables, a 24 ms target and an overlay. It also passed with staggered input and a display link that requests a faster refresh without holding frames.

### Drawable depth and display-link preference

[Presentation protocol](../Experiments/Presentation/README.md). Contiguous preflight passed at ≥92% CPU idle and ≤5% GPU use, nominal, AC. The 3024×1964 bare surface used the reference clip and staggered arrivals. Each visit had 120 warmup and 600 measured frames. Input timing error was at most 1.02 ms. Each method had two visits in reverse order. In the table, delivery and intervals >25 ms are totals, mean presentation latency covers displayed images and RMS is root mean square deviation from a 16.67 ms display interval. Columns with two values report visits separately. No picture met 25 ms from input to presentation. Do not compare the bare surface directly to live measurement conditions.

```sh
LUMADECK_BENCHMARK=1 Scripts/idle-gate.swift -- /bin/bash -ec '
  for mode in arrival split duo split-duo hint hint split-duo duo split arrival; do
    .build/presentation/present bench Playback "$mode" .build/reference.hevc staggered 12
  done'
```

| Method | Shown / 1,200 | Gaps >25 ms | Interval RMS ms | Mean latency ms | p95 latency ms |
| --- | ---: | ---: | ---: | ---: | ---: |
| Immediate | 1,200 | 39 | 6.60 / 5.27 | 33.49 / 33.98 | 41.125 / 41.625 |
| Split | 1,200 | 66 | 7.33 / 5.27 | 33.30 / 33.43 | 40.500 / 41.375 |
| Two drawables | 1,191 | 8 | 1.41 / 0.83 | 41.63 / 45.51 | 45.500 / 49.500 |
| Split, two drawables | 1,200 | 36 | 5.36 / 6.33 | 32.83 / 32.55 | 40.375 / 40.875 |
| Refresh preference | 1,200 | 114 | 8.52 / 6.82 | 32.97 / 34.25 | 37.625 / 37.500 |

Two drawables alone smoothed intervals but lost nine pictures and increased delay. Split with two drawables preserved delivery but failed to improve cadence consistently. A faster display-link request alone produced a median callback period estimate of 8.375 ms and did not reliably improve actual presentation. This first lab revision summed split command intervals, which can overlap. Exclude its split GPU times. The revised lab measures their union and tests overlapping, disjoint and nested intervals. Delivery and display timestamps are independent of that calculation.

### Moving scene with paired input

The first preflight timed out with competing activity. A fresh block passed at ≥91% CPU idle and ≤9% GPU utilization, nominal, AC. Same geometry and visit lengths as above. The motion clip used alternating 0 and 12 ms input delays. The label variant puts the Metal surface in a layer-backed container beneath a changing label. Comparison to the bare layout includes both hierarchy and overlay. It cannot separate their effects. A timed target of 24 ms is relative to nominal source time, leaving 12 ms after the intentionally delayed arrivals before that target. Count actual display times.

```sh
LUMADECK_BENCHMARK=1 Scripts/idle-gate.swift -- /bin/bash -ec '
  trial() { LUMADECK_LAB_BADGE=$1 .build/presentation/present bench Playback "$2" .build/motion.hevc paired 24; }
  trial 0 arrival
  trial 1 arrival
  trial 1 split-duo
  trial 1 split-duo-target
  trial 1 split-duo-target
  trial 1 split-duo
  trial 1 arrival
  trial 0 arrival'
```

Each row is a visit with 600 due pictures. Latencies and RMS deviations are in ms. The last column uses the GPU end timestamp and actual drawable presentation time. Timing error against the paired input schedule peaked at 2.08 ms.

| Method | Shown | Within 25 ms | Within 33.33 ms | Gaps >25 ms | Interval RMS | Mean latency | p95 latency | p95 after GPU |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| Immediate, bare | 600 | 0 | 47 | 74 | 7.85 | 39.06 | 42.500 | 25.125 |
| Immediate, label | 600 | 0 | 265 | 53 | 7.02 | 36.19 | 44.500 | 25.125 |
| Split, two drawables, label | 600 | 0 | 153 | 94 | 8.99 | 37.24 | 43.750 | 25.000 |
| Split, two drawables, 24 ms, label | 600 | 0 | 39 | 31 | 8.35 | 38.57 | 41.750 | 24.875 |
| Split, two drawables, 24 ms, label | 600 | 0 | 0 | 3 | 8.33 | 37.84 | 40.500 | 24.250 |
| Split, two drawables, label | 600 | 0 | 294 | 68 | 8.32 | 34.46 | 37.125 | 20.000 |
| Immediate, label | 600 | 0 | 298 | 38 | 6.74 | 35.56 | 45.000 | 24.625 |
| Immediate, bare | 600 | 0 | 0 | 9 | 8.33 | 37.60 | 40.250 | 23.250 |

The direct label layout had lower mean latency and lower interval RMS in both visits than the bare surface. Its p95 latency was higher. The split approaches failed to improve interval RMS against immediate submission with the label. In particular, a small number of gaps strictly over 25 ms can coexist with large deviations around the desired period. No schedule met the local 25 ms deadline objective. These are deliberately irregular synthetic arrivals. The screen refresh was not independently locked. Compare live GPU-end-to-display samples before ascribing a similar delay to the owner’s setup.

## Build 9 · continuous playback measurements

The [recorder tests](../Tests/LumaDeckTests/PlaybackRecorderTests.swift) use an accelerated clock with independent manual and automatic sections, temporary storage and no console. The full-rate test emitted 1,296,000 synthetic sources over 360 simulated minutes, then one more source in a final 13.25-second interval. All 361 reports were readable, with the expected delivery counts. Additional cases covered late callback attribution, admission straddling a minute boundary, a disconnect during pending work, generation changes, failed storage and preservation of an incomplete final report. All 87 tests passed. This does not measure the overhead of recording on live playback, memory growth during real play or six-hour thermal stability.

The offline suite passed before finalizing the callback changes. Two preliminary passive windowed replays decoded all 120 pictures but displayed only 7 and 41. Visibility was not independently established. Those runs passed the minimum accounting test but failed to establish acceptable delivery. After the final rollover and shutdown edits the full unit suite passed again, the release was repackaged, and the signed installed replay decoded 120, presented 116, replaced two and skipped two without failures. These short cold runs are unsuitable for attributing a performance change. The renderer and model are unchanged.

A temporary copy with a different bundle version and binary digest was signed independently. The copy and the installed build passed each other's designated requirements. The previous ad hoc build was preserved by the installer. No Keychain pairing was read for this check, and confirmation of the system prompt on normal launch is pending.

## After build 9 · Council checks

### Repeated video headers

On the local hardware decoder, split the first synthetic HEVC fixture picture into its standalone VPS/SPS/PPS plus two static HDR SEI messages, then the IDR without SEI. Submit the IDR again with byte-identical inline VPS/SPS/PPS and no SEI. Finally send an explicit standalone profile with the same three parameter sets and no SEI, then another IDR. Temporarily count hardware session creations and inspect the fallback metadata passed to the frame. On build 9 the decoder recreated the session at picture two and lost both fields. After the change it reused the session through picture two, retained 24 bytes of mastering data and four bytes of light data, then correctly cleared both fields and recreated the session at picture three. [Regression coverage](../Tests/LumaDeckTests/VideoTests.swift) also checks changed parameters and inline light overrides. The occurrence of this sequence during real play and any visible change are unknown.

### Audio recovery

Run [the offline probe](../Experiments/Audio/refill.c) from the project root. It never opens an audio device.

```sh
mkdir -p .build/audio
xcrun clang -std=c11 -O2 -Wall -Wextra -Werror -ISources/CAudio/include \
    Experiments/Audio/refill.c Sources/CAudio/Audio.c -framework AudioToolbox -o .build/audio/refill
.build/audio/refill
```

At 48 kHz, 14 packets of 480 frames across 13 pulls of 512 leave 64 frames. The next pull pads 448. Even with 1,440 frames replenished before the following pull, the mixer pads another 512. That is 20 ms of padding including the decay ramp. Build 9 deliberately resumes only on callback boundaries after at least 10 ms.

The probe models earlier restart by splitting the next pull at the remaining refill boundary when normal prefill is available and enough data would remain. This approximates timing only. A separate temporary mixer prototype also reduced padding in the reproduction from 960 to 480 frames. For each policy the probe simulates 12 s at 48 kHz with 128/256/512-frame pulls, batches of 1–3 packets, 0–672 frames of delay spread in steps of 112 and 24 deterministic seeds. Each row covers the same 1,512 schedules. All counts are totals across schedules. Late padding starts after the first second.

| Minimum remaining reserve at split | Underruns | Padded frames | Late padding | Dropped frames | Cases with more / fewer underruns than build 9 |
| --- | ---: | ---: | ---: | ---: | ---: |
| No split, build 9 | 1,376 | 1,530,624 | 78,976 | 95,712 | — |
| One packet | 1,405 | 1,419,008 | 33,216 | 20,096 | 119 / 22 |
| Two packets | 1,358 | 1,438,400 | 36,352 | 20,096 | 72 / 22 |
| Three packets | 1,376 | 1,529,856 | 78,784 | 95,712 | 0 / 0 |

The first two alternatives reduce aggregate padding and discards, yet each increases late padding on 25 schedules. The third barely changes total padding and cannot improve the 1,440-frame example. Keep the production recovery path. No virtual-clock result establishes audibility or live packet behavior.

### Accounting

The full-rate accelerated suite passed 88 tests. The windowless presentation self-test separates a 17 ms wait for a superseded picture from three completed 2 ms waits. The production audio path passed all 27 original virtual-minute checks. No GPU performance trial or live playback took place for this change.

### Paired HDR rendering

[Reproduction steps](../Experiments/Parity/README.md). The installed fallback's arm64 libplacebo library and the local 7.387.0 library have matching Mach-O build UUIDs. The integration checkout's FSRCNNX-16 shader matches the pinned model digest. The new standalone reference exercised the actual libplacebo high-quality preset with this hook. Pass reports confirmed debanding, neural reconstruction, EWA Lanczos Sharp enlargement and Hermite reduction. The default also reported peak detection and a spline tone map. A second control disabled peak detection.

The 120-frame wind-farm scene produced 41.575 Mbps. HEVC SHA-256 was `02038a5067788ae77e3ffc403468872d3d74c036f97c32961f00a8fbb4a5a061`, unchanged from the earlier fixture. Full ordered RGB SHA-256 was `a8bbecb6a619c1a33a35c0bd4eb6edd6b7f1e258d9b63332a003057937448730`. Each arm used the same decoded pixels. Lower root mean square error is better. Units are 10-bit PQ code steps. Temporal errors compare changes at fixed screen coordinates over 118 within-shot pairs.

| Renderer | RGB | Edges | HUD | Highlights | Temporal | HUD temporal |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| LumaDeck playback | 22.302 | 59.576 | 69.895 | 16.091 | 22.527 | 1.479 |
| HQ + Advanced shader | 28.192 | 75.303 | 94.215 | 19.854 | 26.025 | 2.439 |
| HQ + Advanced, peak detection off | 28.497 | 76.686 | 95.424 | 15.845 | 26.073 | 2.480 |

Native RGB RMSE was 20.9% lower than the default reference on these 617,258,880 pixels. The fixed-peak variant had 1.5% lower highlight RMSE than native. The separate production pipeline lab reproduced the native aggregate. Independent pooling of all per-frame scores matched both comparisons. The old 20-sample protocol also reproduced the earlier native RMSE of 22.335.

One preflight expired due to competing activity. Only untimed pixel checks ran. These results cover synthetic image reconstruction, with one clip and two shots. They cannot establish superiority in games, latency, speedup, perceived sharpness, smooth delivery or thermal performance. No app or console session was opened.

### Timing and recovery checks

The pre-change session reducer produced retry delays of 1, 2, 4, 8 and 12 seconds and returned idle after the sixth simulated retryable loss. No playback timing reached that reducer. In the revised [session tests](../Tests/LumaDeckTests/SessionTests.swift), six losses separated by ten minutes of simulated presentation progress each produced a one-second retry with wake disabled. Short, stale and interrupted progress still exhausted the budget. A synthetic C event check counted two failed video repairs while connected, none before connection or after shutdown. The Swift report test accounted for failures with no subsequent video callback.

The [presentation self-test](../Experiments/Presentation/Delivery.swift) used 120 warmup and 2,160 measured synthetic sources on a 60,000/1,001 Hz clock. The deliberate input jitter advanced one phase per group of 60. A simulated display 12 ms after nominal source time produced 2,159 two-period intervals against the ideal 120 Hz grid. Both 24.99 and 25.01 ms classified as three periods in the app telemetry test. These are generated timestamps. They do not measure panel refresh, speed or latency. A dry run with a stub executable verified two visits to each window and process-activity combination. The real fullscreen path has only been compiled.

The release build and 93 offline tests passed. The full-rate virtual recorder test exercised six hours at 60 Hz, with display intervals carried across minute boundaries and GPU-end matching in each section. The audio checks exercised 27 synthetic minutes plus 32 receiver histories and startup cases. Ring accounting included prefill, rejected writes, trimmed backlog and late pulls on a retiring route. No live console, physical sound output or timed GPU run was involved.

### Audio sequence accounting

Run `Experiments/Audio/receiver.sh` after preparing dependencies. The [synthetic check](../Experiments/Audio/feedback.c) calls the linked receiver and reads the same packet statistics used for congestion reports. The test has no transport. Each row spans 20 source units after startup and a counter reset. The final packet arrives in every case. Received and lost columns count datagrams.

| Input | Audio units delivered | Linked received / lost | Offline candidate received / lost |
| --- | ---: | ---: | ---: |
| One source per packet | 20 | 20 / 0 | 20 / 0 |
| Duplicate fourth packet | 20 | 21 / 20 | 20 / 0 |
| Missing fourth packet | 19 | 19 / 1 | 19 / 1 |
| Missing fourth, duplicate eighth | 19 | 20 / 0 | 19 / 1 |
| Two sources per packet | 20 | 10 / 10 | 10 / 0 |
| Continuous across sequence wrap | 20 | 20 / 0 after narrowing | 20 / 0 |

In the pinned library, the audio receiver passes the first frame index once per datagram. The packet counter compares the number of arrivals with the distance between frame indices. A duplicate can make the arrival count exceed the span, triggering a branch that counts the whole span as lost. One duplicate can also hide a missing packet. On wrap the subtraction produced an internal loss of 2⁶⁴ − 65,536. Narrowing that count to 16 bits produced zero in this example. This test did not send a congestion report.

With a duplicate and 800 additional synthetic video packets received without loss, the shared estimate became 20 / 841, or 2.378%. The old default 5% cap would leave it unchanged. This example establishes a possible error in receiver feedback. Live packet grouping, duplicate frequency, console bitrate adaptation and any link to stutter remain unmeasured.

The lab candidate tracks unique packet positions within a fixed-width sequence window. It passed all 502 generated combinations of absent or duplicated packets with one or two source units, plus separate checks for wrap, reordering and bounds. The original 32 audio histories passed as well. The candidate depends on a known first position, at most 64 slots and stable grouping. It cannot infer a missing tail without a later arrival. Before adoption, check variable grouping, delayed arrivals spanning reports and concurrent resets. Keep the trial separate from playback and use aggregate counts only.

### Build 10 offline release check

The installed build includes the HDR header fix, bounded retry replenishment after sustained visible playback and additional aggregate counters. It retains the immediate single 16-channel renderer and the previous transport settings. The alternative audio sequence estimator remains in the offline experiment.

The release package passed signature checks and matched the installed executable. The installer verified the old and new signing requirements against both versions. All 93 tests passed with full-rate recorder simulation, as did 27 virtual audio minutes, the linked receiver histories and the 502 fixed-width lab cases.

The installed binary ran the 120-picture synthetic fixture with `--smoke`. It decoded all 120, replaced one, submitted and completed 119, presented 117 and skipped two, with no failures or rejections. Five display intervals exceeded 25 ms with regular adjacent input. This cold windowed check establishes basic operation. Fullscreen cadence, real audio, ordinary Keychain access and any performance improvement still require live evidence.

## Build 11 · offline comparisons

The machine remained on the existing native arm64 stack. No real console, local registration, capture or audio output was involved in these experiments.

### Mapping and color

The [cooperative mapping test](../Experiments/Cooperative/README.md) used four 18×10×16 half-precision tiles, one per 3×3 mapping dispatch. Each threadgroup uses 5,760 bytes of shared storage. Every one of 240 full-size reconstructed luma frames matched the selective implementation bit for bit on both the baseline and candidate dense checks. Against FP32 math with half feature maps on mixed input, worst frame RMSE was 0.000534 and peak difference was 0.007324. Fewer texture requests do not imply an equivalent reduction in GPU time or energy.

The first idle preflight for the display experiment expired without a measurement. The separate dense comparison passed at ≥91% CPU idle and ≤5% GPU utilization with nominal thermal state, AC power and Low Power Mode off. For each clip, the existing and cooperative dense implementations ran in ABBA order. Each visit discarded 120 warmup frames and measured 360 paced frames through the complete offscreen GPU pass. Times below are nearest-rank percentiles of the raw GPU times in ms, pooled over 720 frames per row. Presentation, networking and input are excluded.

| Input | Mapping | Visit p95 | p50 | p95 | p99 | Max |
| --- | --- | --- | ---: | ---: | ---: | ---: |
| Mixed | Direct dense | 9.321, 9.414 | 8.970 | 9.377 | 9.447 | 10.064 |
| Mixed | Cooperative dense | 8.940, 9.003 | 8.597 | 8.981 | 9.081 | 9.239 |
| Motion | Direct dense | 9.455, 9.435 | 9.032 | 9.448 | 9.493 | 9.588 |
| Motion | Cooperative dense | 9.066, 9.067 | 8.649 | 9.067 | 9.128 | 9.167 |

The p95 savings were 4.2% and 4.0%. The 2× target remains open. This first comparison measured dense dispatches only.

The [composition experiment](../Experiments/Composition/README.md) scored 120 frames and 118 consecutive within-shot pairs from the same hash-verified high-resolution reference used in the HQ comparison. Errors are in 10-bit PQ code units. Smaller values are better. These runs excluded timing.

| Final sampling | RGB | Edge | HUD | Highlights | Temporal | HUD temporal |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Playback | 22.302 | 59.576 | 69.895 | 16.091 | 22.527 | 1.479 |
| Cubic chroma | 22.288 | 59.514 | 69.821 | 15.809 | 22.527 | 1.502 |
| Lanczos-2 luma | 22.490 | 60.081 | 70.921 | 15.499 | 22.299 | 1.518 |
| Both | 22.474 | 60.013 | 70.841 | 15.190 | 22.298 | 1.541 |
| Guided chroma | 22.238 | 59.438 | 69.588 | 15.763 | 22.470 | 1.479 |

Combining both filters lowered highlight error by 5.6% while raising HUD error and HUD temporal error. Guidance lowered RGB error by 0.29% and highlight error by 2.0%, with a small increase in HUD temporal error from 1.47873 to 1.47913. Keep each candidate in the lab. Test independently generated scenes, gradients, moving text and highlight integrity before drawing a perceptual conclusion.

### Audio, feedback and teardown

The receiver now matches all 502 fixed-width packet histories. The duplicate example reports 20 received and zero lost. A real gap with a duplicate reports 19 and one. Ten two-source packets produce ten receipts and zero lost. The combined case with 800 video packets and duplicate audio has zero inferred loss. Boundary tests include wrap, reordering, redundant copies, changing widths and a repeated start with a different width. An initial implementation reported one false loss on starts 40, 40, 42 with widths 1, 2, 1. The regression now sees two distinct starts and no inferred gap. A concurrent test retained totals across resets with 100,000 duplicated audio starts and 100,000 video groups. An unbound UDP socket accepted 2,097,152 bytes from a starting size of 786,896 bytes. The harness also simulated denial and failed readback. This does not establish a live buffer size or packet loss rate.

The mixer carries the full 1 ms ramp through a short padded tail. In the constant ±24,000 stereo example at 48 kHz, the largest transition step across a one-frame tail fell from 24,000 to 500 sample units. The new regression covers short tails and restart. PCM between discontinuities, the prefill threshold and the starvation recovery duration are unchanged.

The [clock experiment](../Experiments/Audio/clock.c) tested a fixed target and a learned queue target on the actual C ring. Across 36 virtual ten-minute schedules at ±100 ppm, without a forced stall, the learned target reduced underruns from 203 to 27 and discarded frames from 111,072 to 1,568. With one 60 ms stall, underruns fell from 256 to 94. Matched clocks at the initial jitter settings had zero corrections. Higher jitter caused 1,958 unnecessary adjustments at matched clocks without a stall and 1,666 with the 250 ms stall. Do not introduce continuous resampling into playback on this evidence.

### Selective playback and matched costs

Two more display preflights expired under load without starting a measurement. The next combined series passed preflight at CPU idle ≥93%, GPU utilization ≤9%, nominal thermal state, AC and Low Power Mode off. It used one advisory lock, no builds and serial visits. The playback trial used the normal selective renderer and its cooperative variant. Both keep the full network. The modified selective kernels matched the direct dense reference bit for bit on all 360 pictures across mixed, motion and the high-resolution reference clip.

| Input | Selective mapping | GPU p50 | GPU p95 | GPU p99 | Max | Host wait p95 | Host waits over 16.67 ms |
| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Mixed | Current | 6.599 | 9.725 | 14.121 | 17.690 | 12.611 | 10 |
| Mixed | Cooperative | 6.688 | 9.952 | 13.028 | 18.121 | 13.273 | 8 |
| Motion | Current | 9.237 | 9.793 | 9.859 | 9.987 | 14.436 | 6 |
| Motion | Cooperative | 8.988 | 9.557 | 9.617 | 9.726 | 14.295 | 1 |

Each row pools 720 measured images in the same ABBA design as the dense experiment. Host wait includes decode through the offscreen wait return. These counts do not identify missed presentations. GPU p95 on motion fell 2.4%, while mixed p95 rose 2.3%. Keep the current playback kernel. The separate dense and selective series used different idle windows. Compare only within each series.

### HQ and native render cost

After a ten-second cooldown, [paired cost](../Experiments/Parity/README.md#isolated-render-cost) measured the existing native selective path and the original pinned FSRCNNX-16 shader through libplacebo 7.387.0 HQ on MoltenVK with peak detection. Input planes were ready on both sides. Each pair consumed the same hardware-decoded P010 frame. Timing started after Vulkan upload completion and native texture mapping and ended at the respective GPU wait return. Both produced 3024×1701 targets. No readback, file IO or pixel scoring during a timed call. The original renders PQ, the native path extended-linear RGB. The comparison includes encoder setup, API overhead, shader work and completion waits. It omits transport, decode, input staging, presentation, and the rest of the original application.

Each visit discarded 120 warmup pairs and timed 480 unpaced pairs. Execution order alternated each frame and reversed at the start of each new loop relative to the preceding loop. The ratio divides HQ p95 by native p95. The last two columns use 240 samples each with the indicated renderer running first.

| Visit | Native p95 ms | HQ p95 ms | Ratio | Native first | HQ first |
| --- | ---: | ---: | ---: | ---: | ---: |
| HDR reference 1 | 10.135 | 20.387 | 2.012× | 1.949× | 2.108× |
| Motion 1 | 9.932 | 19.758 | 1.989× | 1.922× | 2.104× |
| Motion 2 | 9.875 | 19.673 | 1.992× | 1.928× | 2.095× |
| HDR reference 2 | 9.749 | 19.723 | 2.023× | 1.981× | 2.117× |

Approximately 2× describes this measured render boundary. The motion visits and the native-first subsets miss a strict 2× threshold. No whole-client, controller, thermal or display speedup follows. The numerical reference replay separately reproduced 22.302 versus 28.192 RGB RMSE and 22.527 versus 26.025 temporal RMSE for native and default HQ respectively. The prior fixed-peak reference did better on highlights. No perceptual verdict follows from this one synthetic scene.

The combined series ended after a further 15-second cooldown when the first passive window failed its visibility or size check. No presentation samples from that series were used.

### Fullscreen delivery

The first foreground activation failed the visibility check during the transition. A later back-to-back launch also failed to enter its Space. The lab now waits for key-window activation, visibility and completed entry, exits the Space before quitting and waits for initial visibility in the passive window. Occlusion, deactivation of the active lab or resizing during playback still invalidates a visit. Both windows passed untimed checks. A separate, verification-only 40 ms injected hold on an acquired drawable forced a replacement. A newer frame completed and displayed on that target with zero additional wait. The split two-drawable stress check also passed callback accounting. These checks do not rank schedules.

The [surface comparison](../Experiments/Presentation/surfaces.sh) on the scrolling clip passed a new preflight at CPU idle ≥94%, GPU utilization ≤8%, nominal thermal state, AC and Low Power Mode off. The eight immediate playback visits reversed order halfway through. Each had 120 warmup pictures and 2,160 measured sources at 60,000/1,001 Hz. All 17,280 due pictures displayed with matched GPU completions, no rejects, skips or replacements and a 0.125 ms upper bin for p95 drawable wait in every visit. The largest deviation from the requested input pattern was 2.005 ms. The active image was 3024×1701 on both surfaces. Drawable heights were 1898 in fullscreen and 1964 in the passive window.

| Order | Window | Activity | Within 25 ms | Arrival p50 / p95 | GPU p95 | GPU end to display p95 | Interval RMS | Above 26 ms |
| ---: | --- | --- | ---: | ---: | ---: | ---: | ---: | ---: |
| 1 | Passive | Critical | 0 | 34.250 / 38.375 | 11.000 | 24.375 | 2.013 | 0 |
| 2 | Fullscreen | Playback | 2,112 | 21.250 / 25.000 | 10.875 | 10.875 | 2.966 | 1 |
| 3 | Fullscreen | Critical | 1,849 | 22.125 / 26.500 | 11.125 | 11.875 | 3.855 | 0 |
| 4 | Passive | Playback | 2,034 | 21.625 / 25.375 | 9.375 | 12.375 | 3.538 | 2 |
| 5 | Passive | Playback | 2,052 | 21.250 / 25.000 | 9.875 | 12.000 | 3.390 | 1 |
| 6 | Fullscreen | Critical | 2,098 | 21.375 / 25.000 | 9.375 | 11.000 | 3.089 | 0 |
| 7 | Fullscreen | Playback | 1,711 | 22.375 / 26.750 | 11.000 | 12.125 | 4.302 | 1 |
| 8 | Passive | Critical | 1,914 | 21.875 / 26.250 | 10.000 | 12.875 | 3.745 | 3 |

All times are in ms. Interval RMS uses a 16.6833 ms period. Arrival starts at the compressed video callback and ends at actual presentation. The fullscreen runs with playback activity delivered 3,823 of 4,320 within 25 ms (88.5%). Both visits missed 99%. Of 2,159 intervals per visit, 902 and 1,966 respectively were more than 0.5 ms from the ideal 120 Hz grid. A fixed refresh grid is a poor assumption for these samples.

The first passive result resembles the older lab. The last visit to that same configuration gave 1,914 within 25 ms. Fullscreen visits with the two activity settings also changed rank. The experiment cannot isolate the effect of activating fullscreen, prove direct scanout or justify enabling latency-critical activity throughout playback. Keep immediate submission. Measure the display mode separately and repeat over varied arrival phases. The lab excludes the console, Wi-Fi, controller, sound and automatic archive.

### Build 11 release checks

The full offline suite passed with 102 XCTest cases, including a six-hour accelerated recorder exercise. The linked 32 receiver cases, 502 fixed-width histories and boundary and concurrency checks passed. The native model, Core ML, reuse, HDR10, VideoToolbox, presentation accounting and packaging checks passed. The app still contains only the full 16-channel model, its changes shader and the video compositor.

The packaged and installed cold offline replays each received and decoded 120 Main10 pictures, submitted and completed 119, displayed 118, replaced one after a wait and skipped one. No errors, rejected pictures or cancellations. These short passive launches include startup and are separate from warmed-up fullscreen measurement. The signed installed executable matched the package, the installer checked compatibility with the previous signature and the installed version was 11. No live launch or console command was used. Validate the saved pairing experience on a coordinated normal launch.

### Strip storage experiment

[Strip rendering](../Experiments/Strips/README.md) matched every reconstructed luma bit on the mixed, motion and reference clips, 360 images in total. With fixed 64-row output regions and a five-row halo on either side, nominal storage for the three feature maps falls from 189.84 MiB to 13.01 MiB. The first five layers process 1,258 rows per picture, up 16.5%, and the command encodes 102 dispatches. Two further preflights timed out under load. Neither launched a timed strip run. No measured speed, heat or energy benefit is established. Keep the experiment outside the application.

## Build 11 follow-up

### Fullscreen refresh request

After a third strip preflight timed out without starting a run, the separate [fullscreen comparison](../Experiments/Presentation/README.md#fullscreen-refresh-request) passed preflight at ≥94% CPU idle, ≤6% GPU utilization, nominal thermal state, AC and Low Power Mode off. The native fullscreen lab used playback activity, no badge, three drawables and the unchanged playback renderer. The only experimental change added a CADisplayLink requesting 120 Hz for all three rate fields. Neither arm waited on that link. The nominal display mode reported 120 Hz throughout. The callback period p50 was in the 8.375 ms bin on each request visit.

Each visit used 120 warmup pictures and 2,160 measured inputs at 60,000/1,001 Hz on a 3024×1898 surface. The clips were the existing 120-picture HDR reference and full-motion stress stream. Each row below combines the two visits in the indicated order. The p95 pairs are per visit in ms. Maximum arrival error against the requested clock ranged from 0.912 to 2.009 ms.

| Clip | Rate request | Visits | Within 25 ms / 4,320 | Misses | Arrival to display p95 | GPU end to display p95 |
| --- | --- | --- | ---: | ---: | ---: | ---: |
| HDR reference | Default | 1, 8 | 4,278 | 42 | 23.125, 22.875 | 9.750, 10.000 |
| HDR reference | 120 Hz | 2, 7 | 4,176 | 144 | 22.750, 25.000 | 10.000, 11.750 |
| Motion | Default | 4, 5 | 4,271 | 49 | 24.625, 24.375 | 10.750, 10.375 |
| Motion | 120 Hz | 3, 6 | 4,166 | 154 | 25.000, 25.000 | 10.875, 10.750 |

All 17,280 inputs were displayed. No interval exceeded 26 ms. All 389 deadline misses had a GPU finish timestamp within budget. A late GPU finish relative to a refresh cutoff can still contribute. The deadline test cannot identify that cutoff, panel scanout or the cause of the remaining delay.

Default playback reached 8,549/8,640 (98.95%), five pictures short of the 99% goal. The request reached 8,342/8,640 (96.55%). Pooled interval RMS was 3.015 ms and 3.255 ms respectively. Of 8,636 intervals in each arm, 4,115 and 4,624 were off the ideal 120 Hz grid. The request did not establish fixed refresh. Keep default playback. A separate comparison of rolling composition deadlines would need matched input and display timing. Do not infer an improvement over the earlier 88.5% result from a new run with different clips, order and conditions.

### Large audio pulls and clock correction

Build 11's five-slice trim threshold at a 2,048-frame pull was 10,240 frames in an 8,192-frame ring. The new regression filled 7,680 frames, pulled 2,048 or 4,096 and submitted another burst. Both original cases rejected the burst and flushed on the next callback. The source fix caps the threshold with room for two packets where prefill permits. Both cases now deliver the latest complete window, retain 480 frames and consume the next pull without rejection or silence. A 7,200-frame pull also checks that trimming never goes below prefill. The 512-frame threshold is unchanged. This does not identify the cause of any live speaker issue. The change is absent from the installed Build 11.

The [longer clock check](../Experiments/Audio/clock.c) requires two consecutive eight-second means more than 192 frames from the starting mean in the same direction. It made zero unnecessary adjustments across all 126 matched-clock simulations. At ±100 ppm without forced stalls it recorded 30 underruns against 203 with the ring alone and 27 with the shorter learned policy. At ±200 ppm without stalls the counts were 942, 1,913 and 127 respectively. One longer-window case regressed against the unchanged control. Keep both corrections experimental.

The focused follow-up passed 16 audio XCTest cases, 27 virtual audio histories, the extended clock comparison, presentation schedule and deadline checks and three synthetic playback-summary checks. No device route, console session or new release package was tested in this pass.

## Build 12

### Build 11 live baseline

Two play periods in one launch produced 40 settled sections. The first two sections include 66 sampled hidden ticks and 230 audio underruns. The second period showed 74,197 of 74,274 pictures across all 21 sections, including the transition. It had 3 underruns near the start. The owner noticed console-side drops at one point without a matching timestamp. The table selects sustained stretches after inspection. Intervals and mean latencies are in ms.

| Section range | Displayed / received | Within 25 ms | Arrival to presentation | GPU | GPU end to presentation | Off ideal 120 Hz grid | Spacing RMS vs 60 fps |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 3–19 | 59,276 / 59,321 | 42,971 | 22.4435 | 7.4518 | 10.7805 | 39,761 | 7.157 |
| 22–40 | 67,034 / 67,074 | 1,390 | 32.8613 | 7.3817 | 21.4413 | 2 | 7.898 |

All displayed frames in these stretches had matching GPU timestamps. The middle section of the transition, 21, averaged 14.46 ms after GPU completion. Its minute aggregate cannot locate an exact transition time. Presentation follows the system's reported timestamp. There is no direct evidence of physical refresh, composition mode or light output.

In all 36 selected sections, a display interval over 25 ms was more common after an input gap over 25 ms than after a 12–21 ms interval. During sections 22–40 this happened on 3,174 of 10,005 long inputs and 1,659 of 25,493 regular inputs. Use consecutive source pairs. Only 2,639 of all 67,034 display intervals exceeded 26 ms. The strict 25 ms cutoff divides the three-period cluster. Arrival is measured after reordering and frame assembly. The new receiver counters are absent from these data.

One of 535 audio gaps over 25 ms was at least half occupied by synchronous video handling. No padding, trims, underruns or rejected pushes in those last 19 sections. Over the 18 complete minutes, the linear trend in queue depth corresponds to +6.82 ppm at 48 kHz, R² 0.386. The two nine-minute halves differ in sign. This is weak evidence for persistent drift.

### Full-quality playback

The prior luma surface at 1920×1080 shrank from 8,294,400 to 4,147,200 bytes. Metal readback preserved all 65,536 R16 codes and all 256 R8 codes. The mixed, motion and reference clips each produced 120 bit-identical luma results against dense reconstruction. All 360 had both HDR10 metadata blocks.

A serialized, offscreen, alternating-order check used the pipeline from the installed Build 11 source at `4d11dc4` and the candidate, with identical model and composition shaders. The idle gate reported CPU idle ≥91%, GPU ≤5%, nominal, AC and Low Power Mode off. Per clip the visit sequence was 11, 12, 12, 11. Each visit excluded its first 120 pictures and kept 360. Pooled nearest-rank timings below are in ms. The wait endpoint includes the host returning from the command-buffer wait.

| Clip | Build | GPU mean | GPU p95 | GPU p99 | Arrival to wait p95 | Arrival to wait p99 |
| --- | --- | ---: | ---: | ---: | ---: | ---: |
| Mixed | 11 | 5.848 | 8.543 | 11.871 | 11.903 | 13.808 |
| Mixed | 12 | 5.771 | 8.589 | 11.922 | 11.751 | 15.383 |
| Motion | 11 | 9.064 | 9.391 | 9.474 | 14.328 | 16.960 |
| Motion | 12 | 9.036 | 9.382 | 9.454 | 14.351 | 16.700 |

No consistent speedup. The mixed wait tail worsened in this small sample. Neither arm measures display latency, energy, or gameplay. Retain the storage reduction for its exactness and footprint. The ≤4.75 ms target remains open.

### HDR reference correction and bitrate sensitivity

The [parity adapter](../Experiments/Parity/HQ.c) previously used (0.680, 0.320) for mastering red. It now matches (35400, 14600) divided by 50000 in the fixture. Both reference input and output use this correction. No playback color change. An additional encode at 10M targeted the observed payload range. The two inputs shared the full 120-frame RGB digest. The lower-rate HEVC SHA-256 is `da45421aa0ab45a072dc403486b7a9c00e8409ac5e0b4ebf23e501d4ec84e850`. The scoring pass is untimed.

| Mbps | Renderer | RGB RMSE | Edge | HUD | Highlights | Temporal RMSE | Max absolute frame RMSE change |
| ---: | --- | ---: | ---: | ---: | ---: | ---: | ---: |
| 10.38 | Playback | 25.695 | 65.773 | 70.714 | 28.290 | 27.358 | 2.637 |
| 10.38 | HQ + Advanced reference | 30.204 | 77.877 | 92.622 | 33.426 | 29.413 | 2.128 |
| 41.58 | Playback | 22.302 | 59.576 | 69.895 | 16.091 | 22.527 | 1.189 |
| 41.58 | HQ + Advanced reference | 28.203 | 75.344 | 94.262 | 19.738 | 26.028 | 1.553 |

The native renderer had lower pooled RGB error on both encodes. It also had a worse worst-frame change at 10.38 Mbps. This one synthetic scene and 118 within-shot pairs per encode cannot establish subjective parity, real game quality, or the original client's complete output.

### Audio and release checks

The cap proposed in `9fc2d22` left only 480 frames after trimming a 7,680-frame backlog. A 4,096-frame pull followed by seven packets then starved, with 4,352 padded frames over two pulls. At a 7,200-frame slice the old ring could repeatedly reject data before reaching prefill. Build 12 keeps the speaker target and increases storage to allow two large pulls. A large trim retains up to three packets. Matched-clock tests exercise 180 grouped-packet phase cases and repeated 7,200-frame pulls. An isolated stop/restart showed the first 512 returned samples could all be from the old route. Synthetic tests cover clearing stale PCM, mono, stereo and a pending overrun. Hardware route switching remains open.

The complete offline suite passed 111 XCTest cases. The additional six-hour virtual run fed 1,296,000 pictures plus a partial section. Five local summary checks passed. The package and signed installation each decoded 120 pictures, presented 118, replaced one, skipped one and reported zero failures or rejections. The final dependency notice was included and the signed binary, resources and installed replay rechecked. The offline checks did not contact the console.

### Build 12 live baseline

The first sustained launch on the installed build produced 26 settled sections over 1,513.19 s including startup and the partial tail. A separate 5.3 s launch is excluded. The owner described smooth motion, good sound and no Mac password prompt. Pairing lookup took under 50 ms and no console PIN was requested. This launch cannot establish whether the earlier prompt is permanently resolved.

- Presented 90,519 of 90,612 received pictures (99.897%, 59.82 per second). There were 60 replacements, 33 skips including 32 in the first section, and zero failures or decoder rejections. All presented pictures had matched GPU timestamps. 63,978 (70.61% of received) met the 25 ms deadline. Timing from assembled frame to reported presentation averaged 22.46 ms, including 6.83 ms of GPU work and 11.24 ms after GPU completion. Controller, console and network delay are outside this measure.
- Of 755 qualifying two-second windows, 751 averaged at most 14 ms after GPU completion. None met the grid-aligned high-delay criteria. Neither diagnostics nor the manual badge was observed. One visibility sample was missed during the opening section. Different gameplay and launch conditions preclude attributing the result to the update. The Build 11 delay remains unexplained.
- Display spacing RMS relative to 60 fps was 6.70 ms. 9,915 of 90,518 intervals exceeded 26 ms, including 1,823 of 36,531 adjacent pairs with regular input (12–21 ms). Frame delivery and motion regularity are distinct.
- All 90,612 delivered video pictures matched receiver observations. Of 14,193 delivery gaps over 25 ms, 99 also had an estimated first-packet gap over 25 ms. No measured queue hold reached 4 ms. There were no reorder expiries, FEC repairs, reported video loss or FEC failures. Time from local packet admission to the assembled callback averaged 4.92 ms. Across the 24 full interior sections the correlation between mean video payload rate and mean assembly time was 0.9998. Larger frames, sender pacing and packet delivery can all contribute. The data do not isolate the network or justify shortening the reorder timeout.
- Five audio underruns, 4,928 padded and 6,624 discarded PCM frames occurred in the first, tenth and eleventh sections. The final 852 s had none. No rejected audio pushes or output clock jumps were reported. Queue-depth trends varied across stretches. Hold continuous resampling and compare longer sessions.

Only aggregate results are retained here. No change to the installed app or playback policy followed this review.

## Build 13 away transport

2026-12-14. The full offline check passed 118 XCTest cases, six playback report tests and the encrypted transport suite. Synthetic router imports included a cropped JPEG QR, a carrier-shared endpoint and a malformed key. The two test peers exchanged an encrypted discovery round trip, two TCP connections and datagrams of 5 to 1,420 bytes on both media-related sockets. Ten repeated uninstrumented runs passed. A separate first race-instrumented check timed out on a single discovery attempt. With the production retry count and allowance for instrumentation on the test reads, the race check passed. No production deadline was lengthened for this test.

The last package and signed installed replays each decoded 120 pictures with zero reported failures. The package displayed 118, replaced one and skipped one. The installation displayed 117, replaced one and skipped two. The 120-frame playback luma comparison was exact. These are cold windowed functional checks, with concurrent work during the last checks. No speedup or live pacing conclusion follows.

The installed importer rejected an unreachable carrier-shared endpoint before writing a new entry. There was no live connection attempt or wake request. A real tunnel, discovery across the router, console control, startup from rest, sustained encrypted gameplay and a return to the home network still need owner-coordinated verification.

## Build 14 offline checks

2026-12-14. The [Council](COUNCIL.md#build-13-review--2026-12-14) reviewed Build 13 at `c8d2355`. The local candidate was built in a separate ignored directory from a Git tree. The installed Build 13 signature, bundle version and executable match were checked separately. No normal app launch, saved pairing read, router contact, PSN request, live PS5 test or display benchmark was part of this work.

- **PSN handoff.** The [standalone C check](../Experiments/PSN/README.md) completed 32 initializations with the same C profile and sinks used by the app. Eight used local numeric loopback and 24 used a locally allocated PSN handle at three request rates. The pinned session initializer selected the appropriate branch. A synthetic video marker, an Opus concealment block, an audio format notification and simulated controller feedback reached their callbacks in every case. The test stopped before remote service access or starting a worker. No account grant, UID binding, NAT traversal, real decode, frame presentation or physical controller was tested.
- **Transport.** Ordinary and race-instrumented Go checks passed. IPv4 and IPv6 loopback peers covered a standalone handshake with no console route, a silent first endpoint followed by a valid peer of the other family, a wrong peer, discovery echoes, two control connections, media datagrams and cancellation of pending dials. The wrong peer never counted as a successful connection. This isolated lab does not run the complete libchiaki session over a tunnel.
- **Queue limits.** One local Unix datagram socket-pair trial with 1,350-byte writes and a paused reader accepted 191 datagrams at a requested 256 KiB and 1,535 at 2 MiB before Darwin returned `ENOBUFS`. The regression test fills a smaller 8 KiB queue, drops one datagram, drains the receiver and verifies a later marker. The observation establishes a failure mechanism and recovery in the forwarding loop. It cannot predict live burst frequency or other buffering.
- **Candidate scope.** 103 selected XCTest cases passed, plus six report reader and four transmission model tests. The GPU, decoder and cropped QR suites, GUI check, smoke replay and fullscreen trials were deferred while another client was open. This was a partial offline check. The last installed baseline remains Build 13. No change to the renderer or live quality claim.
- **Failures during development.** A Go overlay inside the module cache was rejected. The build now adds one method to an isolated, writable copy after module verification. Some first dependency preparations in fresh exports with linked caches exited after the Go archive step without a diagnostic. Repeating preparation in the candidate directory passed, including the package rebuild. A test that forced an immediate second handshake by rewriting its deadline failed on both families. The test now uses the actual production deadline. It passed with normal and race instrumentation. The cause of the rapid repeat failure was not established.

### Synthetic Main10 payloads

One software encode per cell with [the CPU-only experiment](../Experiments/Playback/payload.py). Each input has 120 synthetic pictures at 1920×1080, 60 Hz, HEVC Main10, video-range BT.2020 PQ. The mixed scene includes motion, pairs and a still. The scrolling stress pattern changes across the field. x265 used low-delay average bitrate targets with no B frames or lookahead. Each bitstream passed metadata checks and had 120 complete picture packets, keyframes at indices 0 and 60, and exact agreement between summed packet sizes and file length. The last column identifies the first 12 hexadecimal characters of the stream SHA-256.

| Scene | Target Mb/s | Actual Mb/s | Largest picture, bytes | Y RMSE | p95 at 15 Mb/s, ms | p95 at 25 Mb/s, ms | p95 at 40 Mb/s, ms | SHA-256 prefix |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | --- |
| Mixed | 12 | 3.967 | 95,671 | 9.656 | 25.941 | 10.840 | 6.537 | `e236ed03130c` |
| Mixed | 20 | 4.224 | 122,177 | 9.387 | 52.257 | 14.390 | 7.925 | `5c15737e8213` |
| Mixed | 40 | 3.585 | 167,434 | 9.242 | 89.298 | 30.705 | 11.340 | `b133c00f47ab` |
| Scroll | 12 | 12.648 | 195,010 | 65.159 | 116.179 | 40.216 | 6.791 | `93c712479a48` |
| Scroll | 20 | 21.544 | 261,864 | 47.728 | 863.327 | 104.292 | 37.913 | `49d410154543` |
| Scroll | 40 | 44.142 | 389,544 | 23.346 | 3,734.921 | 1,487.619 | 236.869 | `8843109f130a` |

Y RMSE is the square root of pooled per-picture mean square error against the regenerated 10-bit luma samples, measured before reconstruction. It cannot be compared numerically to the RGB reference scores. The p95 columns model time from whole-picture release to its last transmitted bit. Release one complete picture every 1/60 second into a FIFO at fixed effective video payload capacity. Each picture waits for any unfinished predecessor and then occupies the line for its own bit count divided by capacity. The calculation matched a separate absolute departure-time implementation on 500 deterministic synthetic traces.

Scroll at a 20 Mb/s target averaged less than 25 Mb/s yet produced 104.292 ms p95 in the 25 Mb/s model. Large pictures can build a queue even with spare average capacity. Where the encoded rate exceeds capacity, backlog grows through the two-second clip. The model omits sender pacing, slice-level delivery, audio, headers, FEC, jitter, packet loss, congestion feedback and display timing. It neither measures the console encoder nor predicts a hotspot's latency. Retain the existing requests pending measured delivery and matched HDR comparisons.

### PSN control sequence

2026-12-14, after the [PSN Council](COUNCIL.md#psn-review). Tested the additional source in isolated Git tree `a8f9b9e1`. The private dependency patch verified the pinned input and output digests, rebuilt libchiaki, and passed a second preparation from cache. The signed away preview predates these tests.

- [Standalone checks](../Experiments/PSN/README.md) passed normally and with AddressSanitizer and UndefinedBehaviorSanitizer on the harness translation units. Each run covered 32 playback initializations. Each of the 24 remote cases ran with synthetic control operations, including two consoles sharing a name, a disabled or missing device, changed identities, local recovery, busy status, wake suppression, duplicate attempts and cancellation or failure at each stage. The sanitized run checked that each remote handle allocation became inaccessible after destruction. No full-library leak analysis was performed.
- Seven registration cases covered an identity match, mismatch, absent binding, failure, cancellation, timeout and failed worker startup. The delayed callbacks required the state mutex during join. Five more cases covered RUDP initialization failure, stop during registration, a failed data offer and stop during a stalled offer or data connection. Two started and joined the real session thread. All network operations in those paths were replaced. The twelve-case binary also passed 20 additional consecutive runs.
- The complete offline check passed, including 121 XCTest cases, encrypted loopback, 10 Python tests, synthetic audio, neural verification, 34 GPU comparisons and 19 context, attachment and format checks. Playback luma matched the dense result bit for bit on 120 decoded frames. The isolated ad hoc package passed strict signature verification. In the untimed smoke replay 120 pictures decoded, 119 were submitted and completed, 118 presented, one was replaced and one was skipped. No failed or rejected frames. This is functional coverage only.
- The experiment did not test a login, real service or router discovery, live UDP traversal, wake, busy refusal, throughput or return to LAN. Cancellation during other blocking calls and late discovery cleanup still need coverage. No installed application, pairing or saved login was changed.

### HDR at away request rates

One untimed [Tidal Array](../Experiments/Reference/README.md) run per rate in the same isolated export, with `LUMADECK_FULL_REFERENCE=1` and unchanged Playback. Each run regenerated all 120 uncompressed 3024×1701 RGB originals and encoded its own 1080p60 Main10 input. The ordered original RGB bytes shared SHA-256 `a8bbecb6a619c1a33a35c0bd4eb6edd6b7f1e258d9b63332a003057937448730`. The scoring pass verified both digests and all 120 pictures. Temporal error includes 118 within-shot pairs. Values are root mean square errors in 10-bit PQ codes. Lower is better.

| Target Mb/s | Encoded Mb/s | RGB | Edges | HUD | Highlights | Temporal | HEVC SHA-256 prefix |
| ---: | ---: | ---: | ---: | ---: | ---: | ---: | --- |
| 12 | 12.481 | 25.125 | 64.728 | 70.335 | 26.078 | 26.583 | `c9a811de7d94` |
| 20 | 20.802 | 23.717 | 62.101 | 69.967 | 21.219 | 24.661 | `7865d397de3b` |
| 40 | 41.575 | 22.302 | 59.576 | 69.895 | 16.091 | 22.527 | `02038a506778` |

Compared with the 40 Mb/s target, pooled error rose 12.66% at 12 Mb/s and 6.35% at 20 Mb/s. Highlight error rose 62.06% and 31.87% respectively. The 40 Mb/s pass reproduced the [Build 12 scores](#hdr-reference-correction-and-bitrate-sensitivity) to the reported precision. The results show the effect of encoding this scene at lower bitrates with the same renderer. They cannot establish a perceptual penalty, PS5 rate control, internet performance or a change in playback speed. Keep the home request and reconstruction intact. Test delivery before choosing a PSN rate policy.

### PSN sign-in and Connect

2026-12-14. Tested isolated Git tree `a6a2539b` on top of Build 13 at `c8d2355`. The app and tests use a conditional PSN implementation. The test package is ad hoc signed, separate from both installed Build 13 and the previous signed Build 14 preview. It contains no PSN application registration or global callback handler. Both previous signatures and the PS5 Remote signature verified independently.

- The final offline suite passed 148 XCTest cases, including 27 PSN tests, 10 Python checks, the encrypted loopback test, synthetic audio, neural model verification, 34 GPU comparisons and 19 context, attachment and format checks. macOS emitted a Core Data service connection diagnostic during the test process. No test failure resulted. All 120 decoded fixture frames retained bit-identical 3840×2160 luma against the dense control. Both HDR10 metadata blocks were present on all 120.
- Swift tests cover the hidden and provisioned menu states, the single-use callback, PKCE, expiry, consent refusal, account and pairing changes, console selection, saved link replacement, refresh rotation, a temporary profile outage, one renewal after early expiry, stop during lookup and a confirmed console mismatch during shutdown. Nine scenarios exercise the actual Connect queue using synthetic service, route and worker operations. They cover direct, remote, late local reply, late mismatch, request timeout, no link, permission denial, recovery and validation. No OS browser was opened. No actual Keychain grant was stored.
- All 27 PSN tests passed under Swift ThreadSanitizer. Five asynchronous tests also passed 12 consecutive instrumented repetitions on tree `ee8c279f` before the final dialog copy and availability checks. The four standalone C checks passed normally, under AddressSanitizer with UndefinedBehaviorSanitizer, and under ThreadSanitizer. They cover 32 playback initializations, the control bridge, nine registration cases, five worker cases and the actual device parser with simulated curl transfers. The query test observes the configured five-second timeout and cancellation hook. It measures no real service latency. Prebuilt static libraries retain their original instrumentation.
- Strict package verification passed. In the final windowed smoke replay, 120 pictures decoded, 119 were submitted and completed, 118 were presented, one was replaced and one was skipped. No failures or rejections occurred. The preceding package at `6f8b3974` also displayed 118. An earlier run at `a9e6a0ba` displayed only 46, with 73 skips and one replacement. The cause was not established. These untimed runs check functionality and accounting only. They cannot establish smoother gameplay or a speedup.
- On several fresh exports a low-priority build with direct output redirection stopped at the Python dependency check with an empty log. A diagnostic run observed an unwritable standard output before the script's first setup operation. The Python dependency was present. A retry and a fresh run of `Scripts/deps.sh` with piped output each completed the 239-step pinned build using local Git objects and cached toolchains. The combined dependency digest matched. Cached preparation reported no work. The clean export passed the C checks. No dependency pin or machine setting was changed to obtain a pass.

**Live boundary.** The [remaining application access](../Experiments/PSN/README.md#what-is-missing) is unresolved. No PlayStation sign-in, actual device listing, router contact, console request, wake, live session or fullscreen benchmark occurred. No service contract, hotspot traversal, remote image quality or latency was verified. The installed client was left unchanged.

### Native PSN setup and cancellation

2026-12-14. The [sign-in review](COUNCIL.md#ps5-remote-sign-in-review) used tree `253ae70a`. All account replies, browser returns, console identities and PSN events in the tests were synthetic. The working PS5 Remote app supplied a reference for the [connection sequence](../Experiments/PSN/README.md#connection-sequence) only.

**Reproductions before the fixes.** With the injected network on `41578e50`, a simulated home PS5 replying on the fourth probe lost to the 12 Mb/s PSN path after two misses. A cancelled renewal could lose an already-issued replacement. The native harness at `61dfba87` observed a held lock, a duplicate unlock, a mismatch reported as success, redundant status requests when logging was silent, and missed releases of queue entries, offers and sockets. Changing the device name limit broke an older test that assumed 32 bytes. We updated that test and checked multibyte names and the 128 and 129 byte boundary.

**Verified in the isolated export.** The signed package and Swift tests used tree `1b130ac1`. The last C check at `a6c4d900` also measures closure of the control socket at registration exit. The application code is identical across those two trees.

- 135 XCTest cases passed with RenderTests, SelectiveTests, NeuralTests and VideoTests excluded. The focused set of 42 cases passed both normally and under Swift ThreadSanitizer. It covered 24 account cases, 7 authorization cases, 10 away cases and one launch case. The 15 simulated Connect scenarios include a fourth-probe local reply at 40 Mb/s, seven misses before remote lookup on a direct route, and wake-disabled recovery. A completed renewal survives cancellation only for a still-current link.
- The five [native harnesses](../Experiments/PSN/check.sh) passed normally, with AddressSanitizer and UndefinedBehaviorSanitizer together, and with ThreadSanitizer. Instrumentation applies to the compiled harness translation units. Checks include cancellation, wrong identity, offer disposal, missing candidates and avoiding deletion with an empty session identifier. No PSN service or console was involved.
- Strict signature verification passed. The executable includes libchiaki's PSN session start and has no dependency on a separate player. The [package check](../Experiments/PSN/Readiness.swift) found no LumaDeck PSN registration in installed Build 13 or either Build 14 candidate. A synthetic configuration could construct a request offline. An unexpected callback, unexpected metadata and an unrelated bundle were rejected.

**Earlier rendering check.** Before the last changes, `d48db84e` passed 149 XCTest cases, 34 GPU checks and 19 descriptor checks. All 120 decoded frames had bit-identical 3840 × 2160 luma in the exact comparison. The windowed smoke replay received and decoded 120 pictures, submitted and completed 119, presented 118, replaced one and skipped one. No failures or rejections occurred. An open player precluded repeating the full graphics run on the final candidate.

**Limit.** No live login, token exchange, router check, console connection, wake or fullscreen benchmark took place. The installed app, its registration and PS5 Remote were untouched. The simulation establishes neither PlayStation acceptance nor away playback or a change in live performance.

### PSN sign-in with the chiaki-ng flow

2026-12-14, isolated export of tree `f10e2ed1` on `c8d2355`. PS5 Remote was open, so no window, smoke replay or GPU check ran.

- 136 XCTest cases passed with RenderTests, SelectiveTests, NeuralTests and VideoTests excluded. The 32 PSN cases, 24 account and 8 authorization, also passed under Swift ThreadSanitizer.
- The authorization cases cover client value validation, header parsing, the sign-in address parameters, client authentication on exchange, renewal and account lookup, single use, expiry, malformed addresses, refused client values and owner-entered values loading on first use.
- `Experiments/PSN/check.sh` passed its five C checks without sanitizers.
- The release package built, passed signature verification and reports build 14. The installed executable matches the package byte for byte. Build 13 remains in the installer's backup directory.

**Follow-up.** On first launch away from home, the installed build retried the local search and never offered sign-in. The Session menu stays disabled during retries. The offer had required an off-link, untunnelled route. Tree `74471bcf` offers sign-in after any full miss on a routed network, including one that reuses the home address range. A sixteenth Connect scenario covers it. The 136 cases and the 32 PSN cases passed again. The package is built in `.build/psn-signin.3wm9DJ` and is not installed, because LumaDeck was running.

All client values, sign-in addresses and service replies in these checks were synthetic.

**Owner's first sign-in.** Later on 2026-12-14 the owner signed in on the installed build away from home and linked the PS5. This is one owner-reported pass through the real exchange, account lookup and device list. It has no timing or log.

**First Connect failed.** The app then showed only "Connection unavailable. Retrying". That is the path for a PSN failure before the console request, or for PSN never being tried. The cause is unknown: the library log was off and the retry text replaced the reason. Tree `9ab2fe0b` keeps the reason on screen during retries. It also keeps the library's error and warning lines for the latest PSN setup, plus the step that stopped, in `~/Library/Application Support/LumaDeck/psn-setup.log` with owner-only access. The 136 cases passed again, with the five C checks plain and under address, undefined-behavior and thread sanitizers. The setup form, browser launch and paste sheet have no automated coverage. No sign-in, device list, traversal, wake or away session has run on this build.

**Second Connect failed with a recorded cause.** On tree `9ab2fe0b`, installed the same day, the owner's Connect again failed before the console request. The private log holds one attempt: the notification channel's WebSocket upgrade answered HTTP 403, and session creation stopped with library code 6. Evidence gathered without the owner's sign-in or the console:

- The same upgrade with a made-up, empty or missing bearer value answers 401. A 403 therefore means PlayStation recognised the sign-in and refused this channel.
- `websocket_thread_func`, `get_websocket_fqdn` and session creation in the pinned, patched library are identical to PS5 Remote `da5495ea`. Both link the same static libcurl 8.11.1-DEV with OpenSSL.
- PS5 Remote's own log from 10:14 that day shows the same step succeeding from this Mac after its certificate chain recovery.
- The reference client's `QmlBackend::psnLoginUrl` appends a new client device identifier to the sign-in address. LumaDeck's address had none.

The missing identifier is the most likely cause. It is an inference. No reply stated the reason, and the fix has not run against PlayStation.

**Fix, tree `f35ec522`.** The sign-in address ends with a device identifier from the pinned generator. A link saved without one asks for a new sign-in. A refused PSN setup no longer starts wake-free retries, which never use PSN, and retries keep the first reason on screen. The lobby's **Away from Home…** link is gone. `--check-psn` repeats the refused step [without contacting the console](TESTING.md#psn-sign-in-check). 138 XCTest cases passed with RenderTests, SelectiveTests, NeuralTests and VideoTests excluded, 35 of them PSN and launch cases. `Experiments/PSN/check.sh` passed without sanitizers. On a later tree that differs in documentation only, the 34 PSN cases passed under ThreadSanitizer and the C checks passed under address, undefined-behavior and thread sanitizers.

**Check on the old sign-in.** Tree `9cff5e18` is installed as build 14, with a verified signature and an executable identical to the package. Its `--check-psn` ran twice on the link made without a device identifier, once from the signed package and once installed. Both runs: PlayStation accepted the sign-in, reported all four requested permissions and no sub-account, completed certificate chain recovery, then answered 403 on the notification channel. The system tool's copy of the request also got 403, with no body and no stated reason. A made-up token gets 401 with the same headers. Missing permissions and a sub-account are ruled out. An earlier run from an ad hoc signed copy stalled, most likely on a Keychain prompt.

**Third Connect, new sign-in.** On tree `9cff5e18` the owner signed in again and chose Connect at 16:02 local time. The private log holds no 403. The control connection stopped with library code 9 after `check_candidates` timed out waiting for any candidate to answer, and the app reported a failure after the console request. The channel, the PSN session, the console request and the console's offer therefore all completed. The sign-in with a device identifier is the only change since the refused attempts, so the identifier most likely cured the 403. No packet from the console reached the Mac in about ten seconds.

**Network evidence without the console.** Measured on the same Mac and network within twenty minutes of that attempt, against public STUN servers. No address was recorded.

- One socket received one outside port from four server addresses on the same destination port and a different one on another destination port, 78 and 92 ports apart in two runs. The outside port never equalled the local port. The port a lookup reports is therefore not the port this network uses toward the console.
- 250 sockets sending to one destination received 250 distinct outside ports. 59 were within 37 ports of the lookup's port and 96 within 100. The rest sat about 45,000 lower. The median gap between neighbouring ports was 1. The pinned library's guessing offers 75 ports centred on the lookup's port and probes from 250 sockets.
- The macOS firewall is off. PS5 Remote leaves port guessing at its default, off. LumaDeck's sequence matches `StreamSession::ConnectPsnConnection` apart from UPnP discovery, which found nothing for PS5 Remote either.
- PS5 Remote's 10:14 session that day punched both connections with the same sequence and no guessing. Which network the Mac used then is unknown.

**Port guessing, tree `43fdf443`.** LumaDeck now enables the library's port guessing, raises its descriptor limit from 256 to 1,024 for the probing sockets, and keeps the library's progress lines in the private log. `--check-psn` also prepares the local offer. 138 XCTest cases passed with RenderTests, SelectiveTests, NeuralTests and VideoTests excluded, 35 of them PSN and launch cases. `Experiments/PSN/check.sh` passed plain, with address and undefined-behaviour checks, and with ThreadSanitizer, including new cases for the log buffer and the descriptor limit. ThreadSanitizer was not rerun on the XCTest cases. The change has not run against the console. Whether guessing gets through this network is unknown.

**Console-free check on the new sign-in.** Tree `43fdf443` is installed as build 14 with a verified signature and an executable identical to the package. Its `--check-psn` ran once on the same network at 16:20. PlayStation accepted the sign-in, which now carries a device identifier, and reported all four permissions and no sub-account. The grant now lists `device_type` and `duid` fields that the refused grant lacked. The notification channel opened after certificate chain recovery and the empty PSN session was created, with no 403. That confirms the identifier fix without the console. The offer step got one address from four lookups, found the outside port different from the local port, and engaged guessing with 75 ports. The check exited 0 and removed its session. Reaching the PS5 remains untested.

**Away test deferred.** The owner returned home before any Connect on tree `43fdf443`. Port guessing has still not run against the console, and the network measurements above describe that one outside network only. On the same sources, the 34 PSN XCTest cases passed under Swift ThreadSanitizer.

**Installed replay at home.** The installed build 14 replayed the standard fixture with `--smoke`, without the console: 120 decoded, 119 submitted, 117 presented, one replaced, two skipped, no failures or rejections, exit 0. This is one cold windowed run. Build 14 has had no live local session yet.

**Main folder after cleanup.** `Scripts/deps.sh` brought the main folder's dependencies up to the PSN patches. There, `Experiments/PSN/check.sh` passed and 138 XCTest cases passed with RenderTests, SelectiveTests, NeuralTests and VideoTests excluded, before and after rewording the check's two success lines in the private log. That wording is not in the installed build.

### Home Connect behind a system VPN route

2026-12-14, at home on Wi-Fi, installed tree `43fdf443`. The owner's Connect went to PSN and failed twice. The second attempt timed out waiting for the console to join the PSN session. No address was recorded.

- A system VPN on the Mac held a host route for exactly one address in the home subnet. The peer advertising it had been offline since the morning. Every other home address used Wi-Fi.
- With the owner present, one discovery status query bound to Wi-Fi reached that address and a PS5 answered as awake with no application running. The same query on the system route got no reply. A ping behaved the same way.
- The local search follows the system route, so it missed for its whole budget and Connect moved to PSN. PSN's local candidates use the same route.

**Fix, tree `1dc72fcb`.** Connect [asks the physical interface first](DECISIONS.md#home-console-behind-a-system-vpn-route--2026-12-14) when the system route for the saved address is not direct, and binds that session's sockets to it through a [new library patch](../Scripts/link.patch). On this Mac, without sending anything, the system route resolved to the tunnel and the new lookup to Wi-Fi. 139 XCTest cases passed with RenderTests, SelectiveTests, NeuralTests and VideoTests excluded. The new case covers the home console, a network away that reuses the range, and another console on the link. `Experiments/PSN/check.sh` passed. The packaged replay decoded 120 pictures and presented 118, with one replaced and one skipped. ThreadSanitizer was not rerun. No session has run on the bound path yet.

**First session on the bound path.** At the owner's request the agent quit LumaDeck, installed tree `1dc72fcb` as build 14 and opened it at 19:25. The installed executable matches the package and the signature verified. With the VPN route still present, LumaDeck held one control connection and one stream socket within 18 seconds, both from the Wi-Fi address, and data was arriving. No PSN attempt was made. A bound TCP connection had reached the console beforehand, while the system route timed out. Picture, sound, input and timing were not checked by the agent. The owner's report is pending.

**Cause of the route.** The route belongs to an old device entry in the owner's VPN account, created on 2026-12-06 and last online that morning. It is this Mac's earlier identity. The Mac registered again on 2026-12-14 with route acceptance on, so it began following its own former entry. Earlier builds would have failed the same way. At the owner's request the Mac stopped accepting VPN routes during that session. The route disappeared and the control connection and stream socket stayed up on Wi-Fi.

## Build 15 · direct display

2026-12-14 evening, at home. Mac on Wi-Fi 6 GHz, console wired. The owner approved the screen tests and the live checks and was at the controller for each live run. All lab visits used `Experiments/Presentation` in the production fullscreen window with the playback activity policy and no badge. Every gated series passed one idle preflight (CPU idle ≥93%, GPU ≤10%, nominal thermal, AC) and displayed every due picture with none replaced or skipped.

### Sender pacing

Per-section frame assembly time against payload rate is a straight line through the origin. The Build 12 baseline gives 0.4466 ms per Mbit/s (intercept −0.074 ms), the 19:25 Build 14 session 0.4430. That is a sender spreading each frame at 37.3 to 37.6 Mbit/s, close to the 40,000 kbit/s request. The console reported a mean target of 38.8 Mbit/s in both. Assembly therefore costs about 4.9 ms at 11 Mbit/s before the arrival stamp, and a frame much larger than its predecessor arrives late even when its first packet is on time.

### Presentation without display sync (rejected)

`unsynced` sets `displaySyncEnabled = false` and changes nothing else. Pooled over two visits per cell, 59.94 Hz input:

| Clip · input | Arm | Within 25 ms | Arrival to display, mean ms | After GPU, mean ms | Spacing RMS ms |
| --- | --- | ---: | ---: | ---: | ---: |
| Motion · steady | Synced | 4,258 of 4,320 | 21.16 | 7.32 | 3.09 |
| Motion · steady | Unsynced | 4,319 of 4,320 | 18.45 | 4.43 | 0.90 |
| Reference · steady | Synced | 4,241 of 4,320 | 19.74 | 7.24 | 3.16 |
| Reference · steady | Unsynced | 4,320 of 4,320 | 16.83 | 4.38 | 0.99 |
| Motion · jitter | Synced | 3,989 of 4,320 | 20.67 | 7.09 | 4.88 |
| Motion · jitter | Unsynced | 4,320 of 4,320 | 17.32 | 3.72 | 3.73 |
| Motion · paired | Synced | 623 of 1,200 | 23.81 | 7.37 | 8.04 |
| Motion · paired | Unsynced | 1,200 of 1,200 | 19.74 | 3.50 | 7.14 |

**The owner's eyes overruled these numbers.** On a clip of sweeping bars the synced arm was clean, the unsynced steady arm showed tearing, broken bars and judder, and the unsynced paired arm was worst. `presentedTime` cannot show a tear. Display sync stays on. The switch remains in the lab as a recorded failure. A 10-bit PQ drawable in place of half-float linear gave no benefit in the same series and was removed.

### Why fullscreen was composited

`MTL_HUD_ENABLED=1` names the display path. Read from a screen capture of the lab in native fullscreen on the built-in display, 3024×1898 drawable:

| Layer setup | HUD |
| --- | --- |
| Builds through 14: extended linear half float, EDR on, `CAEDRMetadata.hdr10` | Composited |
| The same with a 10-bit PQ drawable | Composited |
| The same with the video view as the window's only content view | Composited |
| EDR off, no metadata | Direct |
| EDR on, no metadata | Direct |

The system HDR10 tone mapper is what kept the layer in the compositor. The window hierarchy, pixel format and notch area did not matter. Build 14 live showed Composited as well.

### Own highlight roll-off against the system tone mapper

Build 15 sets no EDR metadata and rolls highlights off in `Video.metal` with the BT.2390 curve on the largest channel, fitted to the display's current headroom. It is off when the headroom reaches the stream's peak. Gated ABBA series, motion clip, immediate arrival, sync on, headroom 6.23, declared peak 1000 cd/m²:

| Input | Arm | Within 25 ms | Arrival to display, mean ms | After GPU, mean ms | GPU mean ms | Spacing RMS ms |
| --- | --- | ---: | ---: | ---: | ---: | ---: |
| Steady 59.94 | System, composited | 4,246 of 4,320 | 21.21 | 7.27 | 9.31 | 3.05 |
| Steady 59.94 | Own, direct | 4,299 of 4,320 | 18.65 | 4.58 | 9.40 | 3.74 |
| Jitter 59.94 | System, composited | 3,972 of 4,320 | 20.87 | 7.20 | 9.01 | 4.87 |
| Jitter 59.94 | Own, direct | 4,312 of 4,320 | 18.20 | 4.53 | 9.01 | 4.90 |
| Paired | System, composited | 783 of 1,200 | 22.78 | 6.58 | 8.93 | 6.16 |
| Paired | Own, direct | 1,080 of 1,200 | 21.01 | 4.93 | 8.93 | 5.58 |

The paired visits varied between repeats. Spacing on steady input was slightly less even on the direct path.

**Picture.** HDR screen captures (`screencapture -H`) of a static chart, read as extended linear values where 1.0 is SDR white, at headroom 6.23:

| Patch, cd/m² | Ideal | System, peak 1000 | Own, peak 1000 | System, peak 400 | Own, peak 400 |
| ---: | ---: | ---: | ---: | ---: | ---: |
| 0.5 | 0.005 | 0.0078 | 0.0050 | 0.0085 | 0.0050 |
| 50 | 0.50 | 0.419 | 0.503 | 0.496 | 0.503 |
| 100 | 1.00 | 0.817 | 1.000 | 1.006 | 1.000 |
| 203 | 2.03 | 1.569 | 2.023 | 2.039 | 2.023 |
| 400 | 4.00 | 2.867 | 4.004 | 4.003 | 4.004 |
| 600 | 6.00 | 4.038 | 5.679 | 4.835 | 5.971 |
| 800 | 8.00 | 5.186 | 6.189 | 5.271 | 6.233 |
| 1000 | 10.00 | 6.217 | 6.222 | 5.555 | 6.233 |

When the display cannot reach the declared peak, the system curve darkens the whole range (100 cd/m² white 18% lower) and keeps more highlight separation. The own curve leaves everything below about 500 cd/m² exact and compresses only above it. When the display reaches the declared peak the two agree within about 1% up to that peak. The system path also lifted near-black in both cases. Saturated BT.2020 patches kept their hue on both.

**Live stream.** The PS5 stream declared no mastering or light-level metadata in any Build 15 section. LumaDeck treats it as 1000 cd/m². The display headroom during play was 16 after a ramp of a few seconds, so the roll-off was off and the picture matches Build 14 at this brightness. What the system mapper assumed for an undeclared stream is unknown.

### Live checks

Each row is one ordinary launch of two to three minutes with the owner playing. Sections are one minute. All ran on Wi-Fi with zero lost frames and zero repair failures.

| Run | Request | Game Mode | HUD path | Video Mbit/s | GPU mean ms by section | Replaced by section | Within 25 ms of presented | Arrival to display, mean ms | After GPU, mean ms | Assembly, mean ms |
| --- | ---: | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| 20:22 Build 14 | 40,000 | Off | Composited | 8.0, 12.7, 12.5 | 7.95, 7.28, 7.50 | 109, 3, 10 | 91.6% | 20.39 | 8.50 | 4.84 |
| 20:40 Build 15 | 40,000 | On | Direct | 11.3, 11.4, 11.8 | 11.21, 18.27, 17.27 | 78, 782, 203 | 73.1%, 27.6%, 39.8% | 22.15, 31.61, 29.79 | 5.74, 4.85, 4.75 | 4.98 to 5.15 |
| 20:52 Build 15 | 40,000 | Off | Direct | 12.5, 7.8, 9.6 | 7.21, 7.01, 6.91 | 109, 0, 0 | 95.2%, 96.6%, 97.0% | 17.98, 16.45, 16.89 | 6.54, 5.73, 5.95 | 5.44, 3.40, 4.15 |
| 20:55 Build 15 | 80,000 | Off | not captured | 9.1, 17.4 | 6.32, 7.59 | 305, 257 | 94.3%, 97.0% | 16.14, 17.44 | 6.33, 5.76 | 1.61, 3.31 |

**Game Mode (rejected).** With `LSApplicationCategoryType` set to games and `LSSupportsGameMode`, the HUD reported Game Mode on, and GPU time for the same renderer rose to a 17 to 18 ms mean with a 31 ms p95 and a 39.5 ms maximum while the owner played heavy scenes. 22% of the second minute's pictures were replaced. Across 66 one-minute sections of Build 11 and 12 play the GPU p95 never passed 9.5 ms. The next run without the keys, on the same kind of scenes, stayed at 7.0 to 7.2 ms. Offline, a lab bundle with Game Mode on reproduced only a mild version on the motion clip (means of 9.0 to 12.1 ms against 9.0 to 9.4 ms without). The mechanism is not established. Build 15 ships without the keys.

**80,000 kbit/s (open).** The console reported a 77.7 Mbit/s target and sent each frame at 88 to 94 Mbit/s. Assembly fell to 1.6 to 3.3 ms and the video rate rose to 17.4 Mbit/s in the second minute. Delivery gaps over 25 ms fell from 522 to 961 per minute to 193 to 347. The same run had a 28 second episode of roughly 100 ms stalls about once a second, with 170 audio gaps. One run cannot say whether the higher rate caused it, because the same stalls occur at 40,000. The request stays at 40,000.

### Link stalls

Sound and picture stalled in episodes of 10 to 100 seconds that evening: in the first seconds of most launches, during the 80,000 trial and again in the owner's later play. The system log explains them. Each episode is one period in which macOS switches the AWDL radio on. Every stalled section of the four live checks overlaps one, including the 80,000 trial (AWDL on from 20:56:22 to 20:56:54), so that stall was not caused by the rate. The Mac's link is on a 6 GHz channel and AWDL may not use 6 GHz under this country code, so the radio leaves the link for channels 6 and 149 in a 16-slot sequence of about one second (`[6 0 149 0 0 149 0 0 …]`). Replies to a 5 Hz router ping then arrive late in pairs 0.2 s apart every 1.1 s, 60 to 215 ms.

| 20:15 to 21:30, system log | |
| --- | --- |
| AWDL periods | 23, on for about 950 s of 4,500 s |
| Started by a widget-sync session from the owner's phone (`replicatord`, service `chrono`, advertised as `_asquic._udp` with the AWDL flag), about 32 s each | 19 |
| Started by a nearby device of the owner's asking `rapportd` for AWDL (`_needsAWDL`, `_companion-link._tcp`), 63 to 86 s each | 4 |

The sync connection itself runs over the normal Wi-Fi interface. The listener adds AWDL advertising for about 30 seconds on every session. Sessions came every four minutes for the first 17 minutes of the owner's play and then not for 11.6 minutes. The reason for the pause is not known.

| Router ping at 5 Hz during the owner's play, first 7 minutes | Replies | Over 25 ms |
| --- | ---: | ---: |
| AWDL on | 501 | 103 (20.6%) |
| AWDL off | 2,015 | 20 (1.0%) |

Over the whole 29 minutes: 8,506 replies, none missing, median 2.76 ms, p99 74.8 ms, maximum 215 ms, 274 over 25 ms.

All 20 late replies with AWDL off fall in one 10-second window at 21:03:20. That was a live Wi-Fi scan started by a `system_profiler` query from this investigation. Do not query Wi-Fi details or scan while a session runs.

Game Mode stops the first trigger: with it on from 20:40:33 to 20:42:51 `replicatord` logged that Game Mode "prevents handshaking" and no AWDL period began. It was rejected for the GPU slowdown above. The app sends nothing on AWDL. AirDrop was already off. A sparse ping without a stream delayed 10 to 12% of replies beyond 50 ms, and a video service class gave no consistent change across four runs. The driver did report an "Infra Realtime" peer during the minutes with service-class pings and never during play. Whether that flag changes the AWDL schedule is untested. [Others report the same pattern on this hardware and OS](https://developer.apple.com/forums/thread/847171).

The sync sessions stopped from 21:35 to 22:36, across a restart of the Mac, and then returned every three to four minutes. What pauses them is unknown. **Use iPhone widgets off does not stop it.** The owner turned that switch and automatic brightness off at about 22:54. Sync sessions still switched AWDL on at 22:55:46, 22:59:46, 23:03:48, 23:05:24 and 23:06:37. In a 10-minute session on the installed build from 22:56 the three sections holding an AWDL period had 171, 153 and 202 audio gaps and an input interval p99 near 102 ms. The sections without one had 0 to 4 audio gaps, 99.8 to 100% of pictures within 25 ms, latency 16.1 to 16.3 ms and an input interval p99 under 22 ms. The Metal HUD, captured during an AWDL period, read Direct, Game Mode off, 42 frames a second. Each session is a `replicatord` handshake that the phone starts, with `liveactivitiesd` active. No brightness ramp occurred after the first seconds and one of 312 two-second slices had a GPU-end-to-display mean over 12 ms. Ten minutes without a ramp is not yet proof that the brightness setting removed the bursts.

**The Game Mode slowdown is reported by others on this chip and OS.** A [third-party project's issue](https://github.com/seedds/nxnative/issues/349) describes the same thing on M4 Pro under macOS 27.0 to 27.2: 45 to 180 s after Game Mode engages, the GPU clock falls from about 620 to 338 MHz and stays there while 94 to 98% busy, and GPU time goes from 9.5 to 18 ms. A fullscreen Metal app of about 100 lines reproduced it, and one M2 Pro run did not. Its maintainer knows no public API that keeps the clock up and opted the app out of Game Mode. These are unreviewed reports, not measurements made here, but they match the 20:40 run (GPU 11.2 ms in the first minute, then 17 to 18 ms). The lab's Game Mode runs lasted 10 to 36 s, too short to reach the drop. Apple staff state that no API hints or locks the GPU's power state ([forum 702651](https://developer.apple.com/forums/thread/702651), [forum 670734](https://developer.apple.com/forums/thread/670734)).

Not yet tested: whether **Allow Live Activities from iPhone** off (System Settings, Notifications), Handoff off or AirPlay Receiver off stops the sessions; whether a 5 GHz link on channel 149 makes the AWDL slots harmless; whether a wired link avoids the stalls; and whether a renderer light enough for the lowered GPU clock would make Game Mode usable. The owner rules out switching the phone's radios off while playing.

### Owner's session · 20:59 to 21:29

Build 15, 40,000 kbit/s, Game Mode off, 30 one-minute sections, 1,787 s. Received 106,991 pictures and presented 102,720 (96.0%), 99,240 of them within 25 ms (96.6% of presented). Mean latency 17.24 ms, GPU 7.36 ms, GPU end to display 5.83 ms, decode 1.95 ms. No packet loss, no FEC failure, thermal state nominal. 4,242 pictures replaced, 29 skipped, 1,267 audio gaps, 873 overlapping A/V pauses. Sections grouped by what the system log shows in them:

| Sections | Minutes | Within 25 ms | Latency, ms | GPU end to display, ms | Audio gaps | A/V pauses | Replaced | Input interval p99, ms |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| AWDL on for part of the minute (227 s in all) | 11 | 94.7% | 17.02 | 5.81 | 1,200 | 818 | 3,901 | 92 to 104 |
| Live Wi-Fi scan from this investigation | 1 | 96.3% | 17.77 | 5.97 | 63 | 54 | 305 | 96 |
| Display brightness ramp | 4 | 92.8% | 18.35 | 6.64 | 3 | 1 | 18 | 29 to 31 |
| None of these | 14 | 99.0% | 17.04 | 5.60 | 1 | 0 | 18 | 22 to 30 |

**Brightness ramps.** Six bursts of 4 to 8 seconds showed pictures 15 ms later than usual (GPU end to display 20 to 24 ms, latency 31 to 34 ms, almost none within 25 ms) with normal GPU time, drawable wait and arrival. Each coincides with a 5-second ramp of the built-in display's brightness in the window server's log: the session's first seconds, then automatic brightness stepping between about 69 and 80 cd/m² SDR at 21:10:06, 21:10:33, 21:11:55, 21:28:37 and 21:28:47 with ambient light near 55 lux. No other burst occurred. This is a candidate cause for the unexplained display delay in Build 11. Whether turning automatic brightness off removes the bursts is untested.

The owner's verdict on picture and feel is pending.

### Home request of 80,000 against 40,000 kbit/s

Back-to-back live runs after a restart of the Mac, same game, the owner playing on the television, 206 s each, no AWDL period in either. **The scenes were not matched:** the owner reports walking around during the 80,000 run and busier play during the 40,000 run. Only the pacing rate (frame size over assembly time, about 90 against 38 Mbit/s) is independent of the scene. Treat the within-25 ms, latency and delivery-gap differences as unconfirmed until a run on a matched scene. The 80,000 run was the trial build with the override. The first 40,000 attempt at 22:04:26 started three seconds after the previous quit, connected to nothing and recorded nothing. An unrelated full system profile ran a live Wi-Fi scan in the same second. Its cause was not established. The repeat at 22:08 is the control.

| Run | Target, Mbit/s | Video, Mbit/s per minute | Frame assembly, ms | Delivery gaps over 25 ms | Input interval p90 / p99, ms | Within 25 ms | Latency, ms | GPU end to display, ms | Audio gaps |
| --- | ---: | --- | ---: | ---: | --- | ---: | ---: | ---: | ---: |
| 22:00 · 80,000 | 77.7 | 9.9, 6.6, 14.8, 15.9 | 2.05 | 252 of 12,320 (2.0%) | 20.9 to 24.0 / 25.6 to 26.5 | 98.97% | 16.94 | 5.76 | 2 |
| 22:08 · 40,000 | 38.8 | 17.7, 13.4, 14.9, 14.7 | 6.76 | 2,485 of 12,288 (20.2%) | 25.8 to 27.8 / 28.0 to 30.1 | 96.87% | 18.47 | 6.22 | 5 |

No packet loss or FEC failure in either. HUD at 80,000: Direct, Game Mode off, GPU 8 ms. At matched video rate (the last two sections of each, 14.7 to 15.9 Mbit/s) assembly was 2.80 and 3.08 ms against 6.61 and 6.51 ms, latency 17.82 and 17.54 ms against 19.07 and 18.66 ms. Latency here starts at the completed frame, so the shorter assembly comes on top of it. The encoded video rate and its peaks (21 to 29 Mbit/s samples in both) did not rise with the request, so this is a timing gain and not a sharper picture. With the 20:55 run this is the second run in the same direction. Build 15 requests 80,000 at home. 100,000 is untested. A link that cannot carry 90 Mbit/s bursts is untested.

**Matched scene · 22:36 to 22:48.** The owner parked at one spot and left the controller alone. Four runs of 130 s in the order 80,000, 40,000, 40,000, 80,000 from a trial copy with a temporary override, which was then removed. Video rate 5.2 to 6.9 Mbit/s in every section. The widget sync had returned, so each run has one section with an AWDL period. Receiver figures below use the sections after the first with no AWDL (135 s at 80,000, 59 s at 40,000). Presentation figures use every two-second slice outside AWDL and the first 12 s (197 s and 172 s).

| | 80,000 | 40,000 |
| --- | ---: | ---: |
| Pacing, Mbit/s | 100 to 118 | 39 to 40 |
| Frame assembly, ms | 0.85 | 2.66 |
| Delivery gaps over 25 ms | 19 of 8,080 (0.24%) | 28 of 3,539 (0.79%) |
| Input interval p90 / p95 / p99, ms | 19.9 / 20.5 / 21.6 | 22.4 / 23.3 / 24.8 |
| Arrival to presentation, mean ms | 16.63 | 16.92 |
| Arrival to presentation p50, ms per section | 17.2 to 17.9 | 17.2 to 17.6 |
| GPU end to display, ms | 6.56 | 7.27 |
| GPU, mean ms per section | 6.4 to 6.8 | 6.3 to 6.6 |
| Within 25 ms of arrival | 98.98% of 13,195 | 99.92% of 12,074 |

No loss or FEC failure. The scene-independent gain holds: a frame completes 1.8 ms sooner and arrives more evenly, and the time from arrival to the screen is the same, so pictures reach the screen about 2 ms sooner on a calm scene. Larger frames gain more, in proportion to their size. The large differences in the earlier unmatched pair (within 25 ms, delivery gaps) were mostly the scene. The lower within-25 ms share at 80,000 comes from two bursts of 3 to 6 seconds (at about 22:38:15 and 22:46:55) with no AWDL period, scan or brightness ramp in the log. Their cause is unknown and two bursts cannot be attributed to the rate. A matched busy scene has not been measured.

### Picture spacing in stall-free minutes

The owner watched the laptop during the 22:56 session and reported a decent amount of stutter. Beyond the three AWDL stalls, the recorder shows uneven spacing on screen in every stall-free minute of the evening, in Build 14 and Build 15 alike. One-minute sections with at most eight audio gaps:

| Sections | Input interval SD, ms | Presentation interval SD, ms | Presentation p50 / p90, ms | Held about 8 ms | Held over 26 ms | GPU SD, ms | GPU end to display SD, ms |
| --- | ---: | ---: | --- | ---: | ---: | ---: | ---: |
| Build 14 · 20:23 to 20:25 | 9.0 to 9.2 | 7.3 to 7.7 | 16.8 / 29.2 | 28 to 35% | 13 to 14% | 2.1 | 2.9 to 4.1 |
| Build 15 · owner's session 21:01 to 21:14 | 1.6 to 8.1 | 4.7 to 6.0 | 16.8 / 20.9 to 25.0 | 7 to 15% | 1 to 6% | 1.2 to 2.7 | 2.0 to 7.0 |
| Build 15 · owner's session 21:17 to 21:27 | 3.7 to 8.6 | 5.5 to 7.8 | 12.6 / 20.9 to 29.2 | 9 to 27% | 4 to 17% | 1.1 to 2.7 | 2.3 to 4.7 |
| Build 15 · parked scene at 40,000 | 4.9 to 5.1 | 6.1 to 6.5 | 12.6 to 16.8 / 20.9 to 25.0 | 14 to 16% | 7 to 8% | 2.4 | 4.4 to 4.5 |
| Build 15 · parked scene at 80,000, five sections | 2.7 to 3.5 | 6.7 to 7.2 | 12.6 / 29.2 | 19 to 21% | 10 to 12% | 2.8 to 2.9 | 3.2 to 3.7 |

With an input spread under 3 ms the screen still spread pictures by about 7 ms. The wait from GPU completion to display is spread evenly from 0 to about 12.6 ms. On the parked scene the more regular arrival at 80,000 did not make the spacing on screen more regular. Where the spread comes from was not established from these averages. The per-picture trace below answers most of it.

### Build 11 viewing run · 23:18 to 23:21

The owner asked to see Build 11 again. It was rebuilt from commit `4d11dc4` in an ignored directory, signed, and run live for three minutes. The owner's verdict: the stutter is still there, and Build 15 looks better. The run is not a clean comparison. AWDL was on for 63 s out of every two minutes by then, covering about half the run: every recorder minute had an input p99 of 95 to 106 ms, 72 to 273 audio gaps and 224 to 841 replaced pictures. GPU end to display averaged 8.3 to 11.2 ms and arrival to presentation 19.5 to 21.4 ms.

### Per-picture trace of Build 15 · 23:27 to 23:31

A temporary, uncommitted trace behind an environment variable recorded every picture's arrival, decode, submit, GPU and presentation times and its encoded size in a trial copy of Build 15. The owner watched the laptop for the 240 s run. The trace code is not in the tree. Two AWDL periods fell in the run (the first 18 s and 119 to 151 s) and are excluded below.

**The display steps in 4.167 ms.** `NSScreen.displayUpdateGranularity` is 4.167 ms, the shortest hold 8.333 ms. Every interval on screen was a whole number of steps.

**The stream carried 30 new pictures a second.** Encoded sizes alternate: 7,062 pictures are larger than both neighbours, 7,062 smaller than both, and 28 neither, which is 29.9 larger pictures a second. (A fixed 6 kB threshold, used for the table below, miscounts some 6 to 16 kB refinements as new and gives 31 to 32.) The small pictures cost 4.1 to 4.6 ms of GPU time against 8.9 to 9.1 ms, because most tiles are reused. They are not identical to the picture before: an unchanged picture would cost less. They also arrive sooner, so arrival, GPU end and presentation all alternate short and long. That alternation is the zigzag in the recorder's intervals. The likely reading is that the game rendered 30 pictures a second and the console sent a refinement of each one in between.

**The display path has two states, 14 ms apart.**

| | Fast, 20 to 70 s | Slow, 150 to 230 s |
| --- | ---: | ---: |
| GPU end to on screen, new pictures, mean (p10 / p90), ms | 5.8 (1.9 / 9.0) | 20.3 (17.5 / 24.4) |
| Arrival to on screen, new pictures, ms | 18.7 | 32.9 |
| Intervals on screen, in steps | mostly 3 and 5 | 2, 4 and 6 only |
| New-picture spacing exact against the source | 56% | 79% |
| New-picture spacing off by | one step (4.17 ms) 35%, two steps 7% | two steps (8.33 ms) 21% |

The switch to the slow state came at 71 s and lasted to the end. The system log for that second shows a trackpad touch, the pointer revealed, and a switch between the hardware and software pointer. The pointer was not hidden again before quit: the app hides it only with `NSCursor.setHiddenUntilMouseMoves`, so one movement leaves it visible. The menu bar agent was also busy in that second, so the pointer is the leading suspect and not yet the proven sole cause. The windowed offline smoke run shows the slow state's timing as well (16 to 24 ms from GPU end to screen). The brightness ramps of the 20:59 session added the same 15 ms.

**AWDL was on a quarter to half of the time.** From 23:16 the widget sync started AWDL every two minutes for 32 to 63 s. In the trace run the 119 to 151 s period replaced 534 pictures.

**A 50 ms hitch came every 6 to 15 s outside the AWDL periods.** Sixteen times in the stall-free parts of the run an arrival gap of 48 to 56 ms was followed by a picture of 144 to 161 kB, seven times the usual size, and usually a second large one. The screen held one picture for 50 to 75 ms each time. The recorder counted no lost packets, no FEC failures and no expiries in those minutes, and 19 of 23 delivery gaps in the second minute began at the first packet. The gap therefore starts before the Mac. Whether the console's encoder or the game produces it is not known: the trace does not hold picture types or the transport's frame numbers. A council reviewer found this pattern and it was confirmed against the trace.

**On the fast path the display skips some steps, and an early repeat costs the next new picture its slot.** Four reviewers derived this from the trace and it was re-checked on the stall-free fast section (16 to 67 s). A picture never appeared sooner than 1.3 ms after its GPU work ended. Beyond that:

| Previous interval on screen | First step the picture could make | Step it got |
| --- | --- | --- |
| 3 steps | 4 | 5 in 99% of 596 |
| 2 steps | 6 | 7 in all 207 |
| 2 steps | 5 or 7 | the same step, all 241 |
| 3 steps | 3, 5 or 6 | the same step, all 457 |
| 5 steps | 2 | 2 in 30%, 3 in 69% of 917 |

When the small picture went on screen 2 steps (8.33 ms) after its new picture, the next new picture was never exactly two source periods after the last one (480 cases: 7 steps 43%, 9 steps 50%). When it went on screen 3 steps after, the next new picture was exact in 89% of 1,033 cases. The mechanism is not documented.

Not yet done at this point: a controlled test that showing and hiding the pointer alone moves the display path, picture types around the 50 ms hitches, and a lab test of holding a small picture for 12.5 ms. The next run covers the first two.

### Pointer change and picture types · 00:16 to 00:20

A trial copy of the working tree (pointer hidden again 1.5 s after it rests over the video) with the temporary trace extended by picture type, the transport's loss count and assembly time, and the app's pointer state. Live, fullscreen, 240 s; the owner used the trackpad twice. AWDL periods covered the first 5 s and the last 28 s.

**The slow display state did not appear.** The pointer showed from 93.6 to 101.7 s and from 183.3 to 190.2 s and was hidden again each time. Median GPU end to on screen stayed between 5.1 and 7.2 ms in every 5 s window from 20 to 205 s, and arrival to on screen between 14.9 and 19.3 ms, against 32.9 ms for the rest of the previous run after one touch. While the pointer moved, the share of odd step counts fell from about 80% to 43 to 58% and arrival to on screen rose by 1 to 2 ms. So a moving pointer does not bring the slow state. In the previous run it began 3.4 s after a touch that lasted 0.15 s, which points at a pointer left visible and at rest; this build never leaves it at rest for more than 1.5 s, so that trigger is avoided but not reproduced. The window server logged the same menu-bar activity after each touch in both runs.

**Every 50 ms hitch is a keyframe from the console.** 19 random-access pictures arrived in 236 s, 6 to 37 s apart and mostly 9 to 15 s. All 15 hitches outside the AWDL periods are these pictures: 120 to 160 kB, an arrival gap of 47 to 52 ms, of which 14 to 16 ms is assembly of the large picture and the rest a skipped picture slot before its first packet. The transport reported no lost picture on any of the 14,150 callbacks and the recorder no FEC failure, and the pinned library asks for a keyframe only after an FEC failure, so the app did not request them. The screen held one picture for 50 to 75 ms each time. Why the console sends them is not known.

Checked and ruled out for these keyframes: the console's reported bitrate target stayed at 77.67 Mbit/s and its reported loss at zero in every minute, so it was not adapting; their times show no phase relation to the client's 200 ms congestion reports (resultant length 0.57 for 15 keyframes, the same as at unrelated periods); and the large pictures in the 2 s before and after are alike in size, so they are not scene cuts. Each keyframe is close to one frame period of the bitrate target (162 kB), which is why it takes a full period to arrive whatever the requested rate, and one or two pictures of 125 to 130 kB follow it. The launch settings carry no keyframe interval.

How long each hitch lasts depends on the keyframe's size and on the GPU. The six keyframes of 156 kB or more were followed by a 30 to 32 ms wait for the next picture, the nine of 151 kB or less by 8 to 16 ms: one slot of the 77.67 Mbit/s target holds 155 kB, so a larger keyframe costs a second slot. Eight of the 15 keyframes also took 17 to 23 ms on the GPU against 8.6 to 11.7 ms for the other seven, each after 42 to 49 ms with nothing to render. The same idle time preceded the fast seven, so idleness alone does not decide it. The size split was found by [Astra's review](COUNCIL.md#keyframe-review--2026-12-15) and both were recomputed here.

### Keyframes against reported loss and scene · 00:43 to 00:47

A trial copy of Build 16 with the temporary trace extended by the loss fraction the client last reported to the console, read at every picture. Live, fullscreen, 210 s, unchanged request. The owner was asked to stand still for a minute, play for 90 s and stand still again; what was actually on screen in each part is not yet confirmed. An AWDL period covered the first 8 s.

- **The client reported no loss.** The reported fraction was zero at all 12,449 pictures, no picture advertised zero parity, and the transport lost none. With the earlier checks, nothing the client sends is left as a cause.
- **Every keyframe takes the place of a new picture, never a refinement.** In this run and the previous one together, the picture before the skipped slot was a refinement 27 times of 27. The console holds back a new game picture for one slot and sends it as a keyframe, as the encoder patent cited in the [review](COUNCIL.md#keyframe-review--2026-12-15) describes for a detected scene change.
- **They stopped for 52 s and then came back.** From 12.7 to 65.4 s there was no keyframe; new pictures in that span had a median of 52 to 69 kB and the stream ran at 14 to 19 Mbit/s. From 65 s to the end there were 12, 6 to 18 s apart, with new pictures near 20 kB and 5 to 7 Mbit/s. The ratio of new to refinement size did not separate the two spans. The previous run never exceeded 35 kB and had keyframes throughout.
- Seven of the 12 keyframes took 17 to 23 ms on the GPU against a median of 8.7 ms for ordinary new pictures, as before.

The owner's account afterwards: a helicopter hovering in the game's cinematic camera with changing shots, then flying around, then hovering in the cinematic camera again. So the 52 s without a keyframe contained real camera cuts, which arrived as ordinary pictures of up to 126 kB, and the keyframes came while flying and in the second, lighter cinematic span. They follow a light stream, not cuts or action.

### Keyframes against requested bitrate and frame rate · 00:52 to 00:59

The same trial copy with the request overridden, four launches of 85 s back to back while the owner flew around; the first 10 s of each are left out. AWDL periods covered about 30 s of the first and third launches. The client reported no loss in any of them.

| Request | Stream | Keyframes in 72 s | Keyframe size | Delivery gap before | Held on screen |
|---|---:|---:|---:|---:|---:|
| 25,000 kbit/s, 60 | 10.5 Mbit/s | 1 | 46 kB | 47 ms | 42 ms |
| 80,000 kbit/s, 60 | 5.5 Mbit/s | 5 | 51 to 161 kB | 39 to 51 ms | 42 to 62 ms |
| 40,000 kbit/s, 60 | 5.7 Mbit/s | 5 | 73 to 78 kB | 48 to 52 ms | 38 to 75 ms |
| 80,000 kbit/s, 30 | 6.3 Mbit/s | 5 | 270 to 302 kB | 93 to 99 ms | 104 to 112 ms |

- **Halving the request does not stop them.** At 40,000 every keyframe sat at the smaller one-slot limit (81 kB) and took as long to arrive. At 80,000 the two keyframes of 51 and 89 kB arrived in 39 to 41 ms, so the higher request gives the shorter hitch when the keyframe is not at its limit.
- **A 30 pictures a second request does not stop them and doubles each hitch**, because the skipped slot and the keyframe each last 33 ms. Rejected.
- **The 25,000 launch is not a matched comparison.** Its new pictures sat near the 51 kB limit for a minute, so the scene was the heavy kind that had no keyframes at 80,000 either. Whether a low request stops them in a light scene is untested; it would also cap heavy scenes, which use 14 to 19 Mbit/s unconstrained.
- Arrival to on screen was 16.8 ms median at 80,000, 17.4 at 40,000 and 16.4 at 30 pictures a second.

Not known: what in a light stream makes the console's encoder send them.

### Spacing lab · hold-small against immediate · 00:35

`Experiments/Presentation/spacing.sh live5994 repeat30 "immediate hold-small"` at `d4b0705`, fullscreen, idle gate passed, four visits of 3,120 pictures in mirrored order, all valid (no slow window, 81 to 83% odd steps).

| Arm | New to new exact | One step off | New arrival to screen, mean / p90 | Refinement shown 2 steps after: next new exact |
|---|---:|---:|---:|---:|
| Immediate | 63.1% | 33.4% | 18.84 / 21.41 ms | 0% of 1,022 |
| Hold small pictures 12.5 ms | 64.7% | 32.1% | 19.05 / 21.48 ms | 0% of 981 |

**The lab reproduces the live pattern**: 63% exact against 61% live, never exact after a refinement shown two steps after its picture, 93 to 95% after three. **The 12.5 ms hold changed nothing.** The call was made on all 3,120 refinements and they still reached the screen two steps (8.3 ms) after the new picture about 500 times a visit, so on this display `present(afterMinimumDuration:)` does not keep a picture up for three steps. The 1.6-point difference is a little over one standard error for 3,118 intervals an arm and came with 0.2 ms more delay, so the arm is rejected. Dense reconstruction and the timed arms are unrun.
