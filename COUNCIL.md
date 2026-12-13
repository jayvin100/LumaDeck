# LumaDeck engineering council · 2026-12-13

**Decision** · Keep a single native playback renderer in a standalone preview. Preserve the last working client. Hold an everyday replacement until ordinary launch, delivery, motion quality, input, audio and sustained use are verified. No evidence yet establishes a quality-preserving 2× improvement over either the dense reference or the previous application.

## Scope and evidence

Three fresh reviewers independently received the same complete brief, staged source tree `b07fb7ed27574be217d190bf21b22f9bf31fe2ce` and synthetic data with SHA-256 `22bc4f221933f999ac390739324aab9020225c96692cae90e8b747c5db68bcd2`. All used extra-high reasoning. Each assessed architecture, performance, all six experiments, live readiness and an ordered alternative plan. Each was asked for the strongest objection to its recommendation. They reviewed the pre-fix candidate. The later edits and measurements below are separate work. The earlier review snapshot is identified for provenance and is not a published commit.

The original comparison showed exact reuse reducing mixed mean GPU time by 36.5%, with an unchanged motion p95 and a worse mixed p99. Its reference was **this native implementation** recomputing the full 16-channel network. The previous Qt application has no paired measurement. Old presets were a mistake in the initial UI. There is one playback choice in build 4. Only standalone experiments can select other renderers.

## Independent positions

| Reviewer | Three priorities, in order | Highest-upside proposal | What could overturn it |
| --- | --- | --- | --- |
| Claude Opus 5.5 | Measure display cadence under jitter. Build a high-resolution HDR reference and blinded quality comparison. Qualify long-session reliability and drift. | Preserve exact repeats and slow detail, use less expensive reconstruction on fast movement. Protect HUDs. Blend across boundaries and use hysteresis. | If motion transitions visibly pump or the full network wins blind fast-pan trials, abandon the hybrid. Skip pacing changes if immediate delivery already meets the deadlines. |
| Claude Fable 5.2 | Test rendering before waiting for drawables. Compare lower-cost methods blind. Check the intact network under a CPU/ANE policy. | Fit small directional filters grouped by local gradient orientation, strength and coherence directly at the output scale. Avoid full-resolution feature maps. | Reject for visible loss of fine geometry, poor held-out agreement or unstable motion. Strong real reuse or sufficiently low ANE cost could reorder the work. |
| GPT-6.3 Astra | Fix validation and presentation health. Benchmark entire rendering paths. Prototype a smaller phase-preserving network. | Pack 2×2 luma samples into four channels at 960×540 and reconstruct sixteen output phases. Estimate 3,024 multiply-accumulates per source pixel against 10,448 today. | Time the untrained shape before training. Stop above budget or on phase shimmer. A stable, efficient existing model might avoid the training cost. |

### Consensus and open disagreements

- Keep Swift, AppKit, SwiftUI, a narrow C interface to libchiaki and Opus, hardware VideoToolbox, native Metal and Core Audio. Replacing session orchestration with Rust leaves the measured convolution work unchanged. Keep identity, registration, packaging and the Dock independent.
- The four mappings account for 88.2% of the model's weighted products. Opus suspects arithmetic limits. Fable suspects a mix of memory traffic and dynamic clocks. Astra advises measuring the stages before assigning the bottleneck. Existing data does not resolve occupancy, bandwidth, frequency or energy. Compare paced workloads with back-to-back capacity using the same rendering boundary. A change in ratio is evidence of pacing sensitivity. Attributing it to clocks requires additional measurement.
- All three prioritize real presentation. Opus favors target-time submission under jitter. Fable favors splitting reconstruction from drawable acquisition. Astra wants an immediate baseline, the existing gated scheduler and a bounded display-link design compared before switching. The current extra mailbox is a lab experiment.
- All three reject automatic model-width switching as the normal policy. Opus and Fable would test an emergency cheaper path. Astra favors keeping image quality fixed and exposing overload. Keep the latter policy until simpler paths pass motion and HDR tests. Luma equality alone never justifies suppressing new chroma or presentation.
- Preserve exact selective evaluation as a candidate. Its worst frame after still content matters. The raw per-frame trial subsequently localized the peak to the first image after stills in six of six mixed blocks. The cause remains uncertain.

## What the follow-up experiments changed

Read [the performance record](BENCHMARKS.md) for inputs, samples, error and failures. All measurements are local and synthetic.

| Area | Evidence and decision |
| --- | --- |
| A · Core ML and Metal 4 ML | The CPU/ANE policy took 23.605 ms p95 on an already resident full-size input. Set this implementation aside. The compute plan cannot establish placement. The optional Metal packaging tool was unavailable. |
| B · Low-latency video super resolution | No 1080p scale was advertised. The smaller sources required 8-bit video. Preserve Main10. |
| C · MetalFX | Full HDR conversion, scale and placement beat 2× on mean, missed 4.75 ms p95 on both inputs and substantially changed output on stress patterns. Keep as a quality challenger. |
| D · Custom Metal | Two transformed implementations passed checks against their own full recalculation after halo correction. The 4×4 FP32-dot version took 20.75 ms median block p95 on motion. The 2×2 version missed the target. Stop those variants. A new single-pass cubic filter was closer to the reference than MetalFX by RGB RMSE, with an unmeasured cost. Test directional filters and the packed model next. |
| E · Selective reuse | No difference in final RGB on either 120-frame clip. The new paired motion trial showed a regression. Keep real gameplay reuse, activity masks, onset behavior and display tails as open measurements. |
| F · Adaptation | Move model switching into the test target. Adapt scheduling and redundant work first. Do not claim lower energy from GPU time alone. |

## Findings verified in the reviewed source

Locations below refer to the frozen tree. Severity reflects impact if triggered. Code paths are high confidence. Real-world frequency is unknown.

| Priority | Trigger and evidence | Disposition |
| --- | --- | --- |
| High | Extra validation arguments could reach automatic connection in `Application.swift` lines 56–61 and 107–112. A second probe could see a console already awake in `Attempt.swift` lines 75–91. | [Launch parsing and wake ownership](Sources/LumaDeck/App/Launch.swift) reject unknown combinations. Validation aborts before starting an already-active console, never retries a loss and requires recent presentation on the attempt that issued wake. A targeted probe cannot eliminate competition from someone using the console after a wake. Coordinate every test. |
| High | Decode could continue while no drawable reached the screen. See `Renderer.swift` lines 249–269 and `Application.swift` lines 416–422. | Track fresh presentations and visible-window starvation. Require new input after restrictions. Carry generation through asynchronous rendering failures. Test stale callbacks, hidden windows and recovery. |
| High | A late decoder error disconnected without recovery in `VideoDecoder.swift` lines 86–100 and `Application.swift` lines 391–393. | Connected decoder failures now rebuild through bounded retries without another wake. Decoder-local random-access recovery remains a separate experiment. A persistent GPU failure still ends the attempt. |
| High | Normal app launch failed to contact the console in build 3 despite successful dedicated validation. | Cause unconfirmed. Confirm Local Network, saved Keychain access and one-click play after upgrade with the owner. Avoid new signing identities or permission changes without evidence and approval. |
| Medium | The controller lost its final neutral snapshot when `attempt` was cleared first in `Application.swift` lines 289–292. Failed audio startup only logged an error in `SoundOutput.swift` lines 93–103. Video loss and recovery reports were discarded in `Transport.c` lines 265–270. | Retire the controller before clearing the destination. Expose compressed video payload rate, loss, recovery, audio output status and non-padding PCM pulls. Physical delivery, drift and button-to-photon timing still need validation. |

## Build 5 implementation follow-up

All three proposed algorithms now run in the [same offline harness](Experiments/Challengers/README.md). The directional variant predicts four 2× phases before display resampling. The packed variant uses 2,448 weighted products per source pixel and trained on synthetic pairs. The hybrid preserves the full network in regions its classifier protects. The display lab tests both early reconstruction and explicit presentation times. Normal launch to an awake console with working input succeeded. A live minute exposed audio and video issues. Keep the original client available through qualification.

## Decision rules for the next round

1. Score all due sources, including lost and replaced frames. Test immediate delivery, split submission and target-time scheduling with controlled jitter and bursts. Aim for ≥99.5% delivered and ≥99% within 25 ms of arrival. Report 16.67 and 33.33 ms deadlines too. Reject a persistent frame of added latency. Validate a stable display refresh before interpreting interval counts.
2. Require complete rendering ≤4.75 ms p95 on both mixed and motion at equivalent fidelity. Also compare against half the paired reference. Preserve p99 and report scene transitions separately. Test QoS and sustained performance over longer balanced runs. Quantify actual energy per delivered source where available.
3. Compare with a high-resolution original encoded down to the measured video bitrate. Include fine text, fences, specular highlights, near-black detail, diagonals and subpixel pans. Randomize blind comparisons on the panel. Synthetic error against the neural renderer measures agreement only. Reject visible flicker, ringing, detail loss or HDR clipping. Do not use a small inconclusive preference test to claim equivalence.
4. Qualify the best candidate in a coordinated live trial, then 30–60 minutes and a multi-hour session. Test route changes, sleep, reconnect, disconnect, explicit quit, USB and Bluetooth. Keep the previous client intact through owner acceptance.

## Independent follow-up · Gemini 4 Neon

Gemini 4 Neon reviewed the full owner brief and Git tree `29c637df191f4c8a877b2631b1d7017a9d9b6fa9` (build 6, commit `208c97a`) at extra-high reasoning. This was a new, read-only review of a later implementation. It favored the native stack and one profile, advised against retiring the previous client and put delivery before changing model width.

### Findings checked in source

- **Renderer** · In build 6, [encoding before drawable acquisition](Sources/LumaDeck/Rendering/Renderer.swift) could replace the [last successful token](Sources/LumaDeck/Rendering/NeuralScaler.swift) even if the command was never submitted. The next frame recomputed from scratch. This is a lost optimization. It does not allow stale pixels to pass the validity check. Defer encoding until acceptance in the ordinary path. In the split lab, wait for both GPU completions for timing without blocking submission of composition on a CPU wait.
- **Sound** · The [ring](Sources/CAudio/Audio.c) recovers on a callback boundary. A one-frame remainder can result in a whole silent slice. Trims and silent padding also make abrupt signal steps possible. Smooth discontinuities and test longer gaps. Zero queue errors cannot rule out concealment before PCM production or an output timeline jump. Delayed route retries in [SoundOutput](Sources/LumaDeck/Audio/SoundOutput.swift) could outlive a newer start sequence. Invalidate the older retries.
- **Timing** · The measurement badge is a separate layer. Its effect on display composition is unknown. Stop sampling visibility, queue and thermal levels during callback drain. Correlate overlapping audio and video pauses. No evidence isolates a specific network link or desktop process.
- **Quality and input** · [Final composition](Sources/LumaDeck/Resources/Video.metal) bilinearly samples reconstructed luma and subsampled chroma. The app assumes full clean aperture. Try better resampling, explicit aperture support and safe transfer-function math against known originals. Controller callbacks currently use the main queue. Measure callback jitter before moving motion processing and preserving detach ordering. Real haptic magnitude and recovery on decoder discontinuities remain open.

### Where the evidence stops

The proposed speedups, cache residency, power savings and GPU clock behavior are hypotheses. The paced and isolated workloads have different boundaries. Register pressure, DRAM traffic and GPU frequency were not measured. The existing Winograd generator already uses threadgroup storage. An alternative matrix implementation can change numerical accumulation even with identical weights. Test a single mapping layer with cooperative loads and SIMD-group matrix operations, then full-width strips with halos, against the intact model. Separately, train the packed network against independent high-resolution originals with inter-coded Main10 inputs and test guided chroma. Keep evaluation scenes out of training.

Compare back-to-back capacity separately from paced deadline delivery. Test minimum-duration presentation with paired arrivals and a clock mismatch. Reject a persistent extra frame of delay, visible motion artifacts or a regression on fine text. Keep the existing idle gate while contention is substantial. Repeat with controlled input before attributing a gain to a specific change. A brief coordinated live minute cannot substitute for a sustained thermal trial.

## The Council · build 9 review scope

The Council has four seats. Each lead and its fresh subagents must use extra-high reasoning and the same model for that seat.

1. Google Gemini 4 Neon
2. Claude Opus 5.5
3. Claude Fable 5.2
4. Codex GPT Astra 6.3

Every reviewer independently evaluates the entire playback pipeline using the same redacted owner brief and tree `cf6f17b506afb6fd9ef2dc4432dff23b4b61a159` at `dd6fc9d`. Confirm which subagents participated and flag any missing coverage. Consolidate each model's reports into one position and preserve disagreements within each team. Extra reports give a seat no additional weight.

Compare the evidence for image quality, actual presentation timing, latency, energy and sustained stability. The installed build adds fixes for rollover and shutdown after the review snapshot. Check all findings against the current source and measurements before applying them.

### Findings checked after the build 9 snapshot

- **Astra 6.3** (lead and two fresh extra-high reviewers) prioritizes the gap between actual presentation and GPU completion. Replay identical frames through the fullscreen app hierarchy, comparing immediate playback with the same dense reconstruction precomputed for each synthetic input. A 120-frame 3840×2160 R16Float array alone occupies about 1.85 GiB. Include a direct conversion control, rotate jitter relative to keyframes and separate 59.94 Hz drift from deliberate paired bursts. A cached control changes memory traffic. It cannot isolate arithmetic by itself.
- **Gemini 4 Neon** (lead and three fresh extra-high reviewers) splits on the order of display work and intact-model acceleration. Its lead recommends measuring both first. Try a single mapping layer with cooperative 18×10×16 half-precision loads, then SIMD-group matrix operations and strips with halos. The first trial needs 5,760 bytes of threadgroup input storage. Compare exact output, time and power. Only test the packed joint luma/chroma model if the untrained topology including the compositor can meet its budget.

Both teams favor retaining the current native single profile during qualification. Their suggested phase-aware luma reduction and edge-guided chroma tests should keep full neural reconstruction constant. The current fragment shader uses linear sampling and clamps RGB before transfer conversion. Test pre-clamp excursions, all frame phases, color edges, dark gradients, cuts and motion against held-out originals. The reviewed truth test sampled every sixth frame. The [follow-up](BENCHMARKS.md#paired-hdr-rendering) covers all frames and verifies actual HQ shader passes in the standalone reference. Compare normalized pixels, blind matched-cadence footage and then complete pipeline delivery separately. A lack of preference in a small trial cannot by itself establish equivalence.

**Independent checks** · [Offline evidence](BENCHMARKS.md#after-build-9--council-checks) reproduces the repeated-header HDR problem and quantifies a downside of earlier audio recovery. In the installed source only completed frames supplied drawable wait durations. The new source measures waits before replacement separately. Hidden diagnostic text was formatted every second, including the same GPU histogram twice. The new code skips this work when hidden and keeps bitrate sampling, recording and watchdogs active.

**Limits** · The old passive lab requested latency-critical activity in a borderless window. Neither fullscreen behavior nor the reason for cold skipped drawables follows from that test. GPU frequency, cache residency and physical memory traffic were never measured. Logical texture sizes alone do not establish external bandwidth. Synchronous video admission can wait up to 250 ms on a shared receive path, but no stall has been causally linked to a specific live audio gap. Measure callback delays, arrival spacing, per-pull queue depth and actual post-GPU display time before choosing buffering or synchronization changes. Controller input is dispatched on main and its bounded transport queue can discard old transitions on overflow. No live overflow was established. Collect only timing and counts.

The original review snapshot predates the full-rate recorder test option. The final build 9 tests exercised all 1,296,000 simulated sources. The time and energy cost of recording during real playback is still unknown.

### Opus 5.5 lead review and checks

The extra-high lead prioritizes native fullscreen measurement and the final resampler. It proposes an FP32-transform Winograd matrix implementation with improved lane utilization. The initial three specialist subagents did not establish full-scope extra-high coverage. Two fresh full-scope Opus 5.5 reviewers subsequently completed the common assignment with extra-high effort recorded for both. Their reports count toward the same seat.

- The direct workload requires about 21.66 billion weighted multiply-accumulates per frame. Completing that in 4.75 ms alone requires roughly 4.56 trillion per second. Neither the proposed 5.9–6.6 ms arithmetic floor nor the other teams' predicted matrix speedups have been measured. Test direct and transformed mappings under the same precision, pacing and output checks.
- The pinned transport requests a 100 KiB receive buffer and uses a nominal 16 ms video reorder timeout. Audio bypasses that reorder queue. The affinity callback exists and the minimum feedback interval is marked TODO. Effective socket capacity, thread scheduling, feedback rate and any causal link to stutter remain unmeasured. Keep device and network settings unchanged.
- [A linked receiver check](Experiments/Audio/receiver.c) disproves the proposed permanent two-unit audio backlog on continuous input. In two 12-unit sequences including wraparound, delivery counts went 0, 0, 3, 4 through 12. The jitter queue was empty after every packet from the third onward. A speaker-latency estimate based on a permanent 20 ms hold is unsupported.
- The old integration's HQ preset does have more elaborate final filtering. The [paired HDR results](BENCHMARKS.md#paired-hdr-rendering) challenge the prediction that this alone improves reconstruction error. Preserve separate tests for dark gradients, highlight fidelity and temporal artifacts.

### Full-scope follow-up and decisions

The first **Fable 5.2** review included three fresh reviewers with the full brief and separate areas of emphasis. The lead reported requesting extra-high effort for all three. The nested settings could not be independently verified. Fable puts display attribution and receiver blocking first. It challenges the evidence for selective reuse in gameplay and proposes an arithmetic throughput probe before further kernel work. Its proposed phase-locked presenter depends on reliable source timing. Test it after establishing the fullscreen baseline.

The two additional **Opus 5.5** reviews agree about the lab mismatch, final resampling and the need for a paired original-client baseline. One identified a long-session retry problem and missing failed-repair events. The other emphasizes clock mismatch, per-pull audio depth and the difference between the same coefficients and the same arithmetic precision. Their explanations for the live interruptions differ. We have no evidence assigning them to Wi-Fi, clock drift or GPU frequency.

**Order of work across the four seats**

1. **Establish display delay first.** All four flagged limitations of the passive lab. The [fullscreen option](Experiments/Presentation/README.md#window-and-process-activity) reuses the production window, view hierarchy, badge and application activity. The matched comparison crosses both window paths with both activity settings. Start with immediate delivery and the intact model. Check display geometry and measure both 60 and 60,000/1,001 Hz input, rotating jitter relative to keyframes. Compare live distributions separately. If a delay persists after GPU completion, test late composition and a refresh request independently. A display-link hint alone cannot guarantee the panel rate.
2. **Separate deadline from rhythm.** Three ideal 120 Hz intervals span 25 ms. Counting only intervals above that threshold gives very different scores to nearly identical samples on opposite sides. Keep arrival deadlines and report the new period bins, their residual, longer stalls, full spacing variance and latency tails. Compare the input and display for adjacent sources. Fable would discard the deadline target. Retain it as one response indicator and reject a ranking based on it alone.
3. **Protect sustained play.** [Session recovery](Sources/LumaDeck/Session/SessionMachine.swift) formerly stopped retrying on loss six regardless of intervening play. The new source restores the five-retry budget only after ten minutes of sustained visible progress on the same attempt. No new wake or rest path was introduced. A failed repair can leave the receiver withholding dependent pictures until a keyframe. The [bridge](Sources/CTransport/Transport.c) now counts the failure immediately. A later loss report can overlap it. Keep missing pictures outside the received-picture delivery claim. Measure local admission waits before adding another video queue.
4. **Measure sound before changing it.** The ring already ramps discontinuities. The new counters measure accepted frames, pull count and summed remaining depth. Track sustained movement across long sections on a stable route. One-second queue extrema cannot identify a clock slope. Keep resampling and earlier recovery experimental until they reduce padding and trims without creating audible artifacts or increasing A/V offset. Retain current input behavior until event age, queue overflow and feedback transmission are measured.
5. **Test fidelity and speed independently.** The [matched image comparison](BENCHMARKS.md#paired-hdr-rendering) favors the native path on one synthetic clip. Test additional scenes and a separate fixed-peak highlight case. Test better chroma filtering and luma reduction independently of the network. For speed, compare the whole old and new renderers at equal geometry and quality under balanced load. Report that ratio separately from the internal 4.75 ms and paired half-time goals. Fable and Opus doubt a 2× gain from optimizing the direct model. Neon and Astra see experimental opportunities. A measured arithmetic ceiling and a single-layer prototype can settle which to pursue. The legacy `reused` field is never emitted for selective tiles. Measure dirty and expanded areas and the first moving picture before deciding between selective and dense execution.

No new playback preset, data capture, system setting or bitrate change follows from these reviews. The [offline checks](BENCHMARKS.md#timing-and-recovery-checks) cover counting and recovery behavior. Fullscreen delivery, speaker synchronization, physical input latency, long-session power and perceived quality still require separate evidence.
