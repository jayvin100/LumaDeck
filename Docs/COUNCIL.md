# LumaDeck engineering council · 2026-12-13

**Decision** · Keep a single native playback renderer in a standalone preview. Preserve the last working client. Hold an everyday replacement until ordinary launch, delivery, motion quality, input, audio and sustained use are verified. [Paired timing](BENCHMARKS.md#hq-and-native-render-cost) puts offscreen render-to-finish cost near half that of HQ with the original 16-channel shader. The motion visits fell just short of 2×. Whole-client performance, perceived parity and halving the native dense cost remain open.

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
| High | Extra validation arguments could reach automatic connection in `Application.swift` lines 56–61 and 107–112. A second probe could see a console already awake in `Attempt.swift` lines 75–91. | [Launch parsing and wake ownership](../Sources/LumaDeck/App/Launch.swift) reject unknown combinations. Validation aborts before starting an already-active console, never retries a loss and requires recent presentation on the attempt that issued wake. A targeted probe cannot eliminate competition from someone using the console after a wake. Coordinate every test. |
| High | Decode could continue while no drawable reached the screen. See `Renderer.swift` lines 249–269 and `Application.swift` lines 416–422. | Track fresh presentations and visible-window starvation. Require new input after restrictions. Carry generation through asynchronous rendering failures. Test stale callbacks, hidden windows and recovery. |
| High | A late decoder error disconnected without recovery in `VideoDecoder.swift` lines 86–100 and `Application.swift` lines 391–393. | Connected decoder failures now rebuild through bounded retries without another wake. Decoder-local random-access recovery remains a separate experiment. A persistent GPU failure still ends the attempt. |
| High | Normal app launch failed to contact the console in build 3 despite successful dedicated validation. | Cause unconfirmed. Confirm Local Network, saved Keychain access and one-click play after upgrade with the owner. Avoid new signing identities or permission changes without evidence and approval. |
| Medium | The controller lost its final neutral snapshot when `attempt` was cleared first in `Application.swift` lines 289–292. Failed audio startup only logged an error in `SoundOutput.swift` lines 93–103. Video loss and recovery reports were discarded in `Transport.c` lines 265–270. | Retire the controller before clearing the destination. Expose compressed video payload rate, loss, recovery, audio output status and non-padding PCM pulls. Physical delivery, drift and button-to-photon timing still need validation. |

## Build 5 implementation follow-up

All three proposed algorithms now run in the [same offline harness](../Experiments/Challengers/README.md). The directional variant predicts four 2× phases before display resampling. The packed variant uses 2,448 weighted products per source pixel and trained on synthetic pairs. The hybrid preserves the full network in regions its classifier protects. The display lab tests both early reconstruction and explicit presentation times. Normal launch to an awake console with working input succeeded. A live minute exposed audio and video issues. Keep the original client available through qualification.

## Decision rules for the next round

1. Score all due sources, including lost and replaced frames. Test immediate delivery, split submission and target-time scheduling with controlled jitter and bursts. Aim for ≥99.5% delivered and ≥99% within 25 ms of arrival. Report 16.67 and 33.33 ms deadlines too. Reject a persistent frame of added latency. Validate a stable display refresh before interpreting interval counts.
2. Require complete rendering ≤4.75 ms p95 on both mixed and motion at equivalent fidelity. Also compare against half the paired reference. Preserve p99 and report scene transitions separately. Test QoS and sustained performance over longer balanced runs. Quantify actual energy per delivered source where available.
3. Compare with a high-resolution original encoded down to the measured video bitrate. Include fine text, fences, specular highlights, near-black detail, diagonals and subpixel pans. Randomize blind comparisons on the panel. Synthetic error against the neural renderer measures agreement only. Reject visible flicker, ringing, detail loss or HDR clipping. Do not use a small inconclusive preference test to claim equivalence.
4. Qualify the best candidate in a coordinated live trial, then 30–60 minutes and a multi-hour session. Test route changes, sleep, reconnect, disconnect, explicit quit, USB and Bluetooth. Keep the previous client intact through owner acceptance.

## Independent follow-up · Gemini 4 Neon

Gemini 4 Neon reviewed the full owner brief and Git tree `29c637df191f4c8a877b2631b1d7017a9d9b6fa9` (build 6, commit `1cacfc6`) at extra-high reasoning. This was a new, read-only review of a later implementation. It favored the native stack and one profile, advised against retiring the previous client and put delivery before changing model width.

### Findings checked in source

- **Renderer** · In build 6, [encoding before drawable acquisition](../Sources/LumaDeck/Rendering/Renderer.swift) could replace the [last successful token](../Sources/LumaDeck/Rendering/NeuralScaler.swift) even if the command was never submitted. The next frame recomputed from scratch. This is a lost optimization. It does not allow stale pixels to pass the validity check. Defer encoding until acceptance in the ordinary path. In the split lab, wait for both GPU completions for timing without blocking submission of composition on a CPU wait.
- **Sound** · The [ring](../Sources/CAudio/Audio.c) recovers on a callback boundary. A one-frame remainder can result in a whole silent slice. Trims and silent padding also make abrupt signal steps possible. Smooth discontinuities and test longer gaps. Zero queue errors cannot rule out concealment before PCM production or an output timeline jump. Delayed route retries in [SoundOutput](../Sources/LumaDeck/Audio/SoundOutput.swift) could outlive a newer start sequence. Invalidate the older retries.
- **Timing** · The measurement badge is a separate layer. Its effect on display composition is unknown. Stop sampling visibility, queue and thermal levels during callback drain. Correlate overlapping audio and video pauses. No evidence isolates a specific network link or desktop process.
- **Quality and input** · [Final composition](../Sources/LumaDeck/Resources/Video.metal) bilinearly samples reconstructed luma and subsampled chroma. The app assumes full clean aperture. Try better resampling, explicit aperture support and safe transfer-function math against known originals. Controller callbacks currently use the main queue. Measure callback jitter before moving motion processing and preserving detach ordering. Real haptic magnitude and recovery on decoder discontinuities remain open.

### Where the evidence stops

The proposed speedups, cache residency, power savings and GPU clock behavior are hypotheses. The paced and isolated workloads have different boundaries. Register pressure, DRAM traffic and GPU frequency were not measured. The existing Winograd generator already uses threadgroup storage. An alternative matrix implementation can change numerical accumulation even with identical weights. Test a single mapping layer with cooperative loads and SIMD-group matrix operations, then full-width strips with halos, against the intact model. Separately, train the packed network against independent high-resolution originals with inter-coded Main10 inputs and test guided chroma. Keep evaluation scenes out of training.

Compare back-to-back capacity separately from paced deadline delivery. Test minimum-duration presentation with paired arrivals and a clock mismatch. Reject a persistent extra frame of delay, visible motion artifacts or a regression on fine text. Keep the existing idle gate while contention is substantial. Repeat with controlled input before attributing a gain to a specific change. A brief coordinated live minute cannot substitute for a sustained thermal trial.

## The Council · build 9 review scope

The Council has four seats. Each lead and its fresh subagents must use extra-high reasoning and the same model for that seat.

1. Google Gemini 4 Neon
2. Claude Opus 5.5
3. Claude Fable 5.2
4. Codex GPT Astra 6.3

**Review complete.** All four seats returned full-pipeline evaluations of the same redacted owner brief and tree `cf6f17b506afb6fd9ef2dc4432dff23b4b61a159` at `91555fc`. All seven direct assignments recorded extra-high effort and completed without pending children. Nested effort is reported by the leads where available. Each model has one seat, irrespective of reviewer count.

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
- [A linked receiver check](../Experiments/Audio/receiver.c) disproves the proposed permanent two-unit audio backlog on continuous input. In two 12-unit sequences including wraparound, delivery counts went 0, 0, 3, 4 through 12. The jitter queue was empty after every packet from the third onward. A speaker-latency estimate based on a permanent 20 ms hold is unsupported.
- The old integration's HQ preset does have more elaborate final filtering. The [paired HDR results](BENCHMARKS.md#paired-hdr-rendering) challenge the prediction that this alone improves reconstruction error. Preserve separate tests for dark gradients, highlight fidelity and temporal artifacts.

### Full-scope follow-up and decisions

The first **Fable 5.2** review included three fresh reviewers with the full brief and separate areas of emphasis. The lead reported requesting extra-high effort for all three. The nested settings could not be independently verified. Fable puts display attribution and receiver blocking first. It challenges the evidence for selective reuse in gameplay and proposes an arithmetic throughput probe before further kernel work. Its proposed phase-locked presenter depends on reliable source timing. Test it after establishing the fullscreen baseline.

The second **Fable 5.2** review and its two fresh full-scope reviewers also prioritize fullscreen presentation, receive timing and input. Both reviewers completed. The addendum flagged different default loss reporting in the old client and the rewrite. The [linked feedback experiment](BENCHMARKS.md#audio-sequence-accounting) found a separate error upstream of that cap. Evaluate the estimator before changing network policy. No new live results accompanied either review.

The two additional **Opus 5.5** reviews agree about the lab mismatch, final resampling and the need for a paired original-client baseline. One identified a long-session retry problem and missing failed-repair events. The other emphasizes clock mismatch, per-pull audio depth and the difference between the same coefficients and the same arithmetic precision. Their explanations for the live interruptions differ. We have no evidence assigning them to Wi-Fi, clock drift or GPU frequency.

**Order of work across the four seats**

1. **Establish display delay first.** All four flagged limitations of the passive lab. The [fullscreen option](../Experiments/Presentation/README.md#window-and-process-activity) reuses the production window, view hierarchy, badge and application activity. The matched comparison crosses both window paths with both activity settings. Start with immediate delivery and the intact model. Check display geometry and measure both 60 and 60,000/1,001 Hz input, rotating jitter relative to keyframes. Compare live distributions separately. If a delay persists after GPU completion, test late composition and a refresh request independently. A display-link hint alone cannot guarantee the panel rate.
2. **Separate deadline from rhythm.** Three ideal 120 Hz intervals span 25 ms. Counting only intervals above that threshold gives very different scores to nearly identical samples on opposite sides. Keep arrival deadlines and report the new period bins, their residual, longer stalls, full spacing variance and latency tails. Compare the input and display for adjacent sources. The first Fable group challenges the deadline target. The second proposes keeping it alongside refresh-relative spacing. Retain it as one response indicator and reject a ranking based on it alone.
3. **Protect sustained play.** [Session recovery](../Sources/LumaDeck/Session/SessionMachine.swift) formerly stopped retrying on loss six regardless of intervening play. The new source restores the five-retry budget only after ten minutes of sustained visible progress on the same attempt. No new wake or rest path was introduced. A failed repair can leave the receiver withholding dependent pictures until a keyframe. The [bridge](../Sources/CTransport/Transport.c) now counts the failure immediately. A later loss report can overlap it. Keep missing pictures outside the received-picture delivery claim. Measure local admission waits before adding another video queue.
4. **Measure sound before changing it.** The ring already ramps discontinuities. The new counters measure accepted frames, pull count and summed remaining depth. Track sustained movement across long sections on a stable route. One-second queue extrema cannot identify a clock slope. Keep resampling and earlier recovery experimental until they reduce padding and trims without creating audible artifacts or increasing A/V offset. Retain current input behavior until event age, queue overflow and feedback transmission are measured.
5. **Test fidelity and speed independently.** The [matched image comparison](BENCHMARKS.md#paired-hdr-rendering) favors the native path on one synthetic clip. Test additional scenes and a separate fixed-peak highlight case. Test better chroma filtering and luma reduction independently of the network. For speed, compare the whole old and new renderers at equal geometry and quality under balanced load. Report that ratio separately from the internal 4.75 ms and paired half-time goals. Fable and Opus doubt a 2× gain from optimizing the direct model. Neon and Astra see experimental opportunities. A measured arithmetic ceiling and a single-layer prototype can settle which to pursue. The legacy `reused` field is never emitted for selective tiles. Measure dirty and expanded areas and the first moving picture before deciding between selective and dense execution.

### Disagreements resolved against the current source

- **Network feedback.** The original integration and upstream default to a 5% maximum reported loss when no override is saved. [LumaDeck](../Sources/CTransport/Transport.c) uses 1.0. The pinned congestion worker combines video and audio counts every 200 ms before applying the cap. An incorrect estimate below 5% survives either policy. Actual old preferences, console response and effects on picture quality remain unknown. Compare delivered bitrate as well as requested bitrate. Keep the socket buffer separate from the advertised receive window.
- **Display.** A windowless check on this Mac found the playback layer already opaque with three drawables after HDR configuration. Verify actual fullscreen composition before removing hidden views or changing drawable format. The 20–25 ms post-GPU p95 came from a passive lab. Treat the three-period metric as diagnostic only when the refresh grid is known. Zero presentation timestamps indicate a skip without identifying its cause.
- **GPU.** The second Fable group would reconsider Winograd 2×2 after image checks. In the [paired motion comparison](BENCHMARKS.md#paired-offscreen-comparison) its median block p95 improved from 9.625 to 8.563 ms against dense, but a block reached 10.875 ms. [Lower error against direct FP32](BENCHMARKS.md#combined-transforms-and-reuse) measures numerical agreement. It does not establish better images than playback or a 2× gain. Keep it as a lab control. Test strip processing and cooperative loads against the same weights, including halo work, before drawing conclusions about heat or bandwidth.
- **Audio and recording.** The pinned receiver already requests Opus concealment for missing units. A ring underrun can occur independently. The current recorder forces a drain before rotating into the next section, and diagnostics formatting is skipped while hidden. The full-rate recorder check covered rollover. A matched replay with and without the recorder is still needed to quantify cost. The first nonzero rumble creates the haptic engine. Measure first-use delay before adding startup work.

No new playback preset, data capture, system setting or bitrate change follows from these reviews. The [offline checks](BENCHMARKS.md#timing-and-recovery-checks) cover counting and recovery behavior. Fullscreen delivery, speaker synchronization, physical input latency, long-session power and perceived quality still require separate evidence.

### Build 11 follow-up

Two fresh code reviews covered the implementation after the four-seat review. Reproduced and fixed a repeated audio start with a changed width, a missing zero in the drawable-wait histogram, a dropped pending-frame outcome during cancellation and audio gap counters sampled on opposite sides of a section boundary. Check the [offline comparisons](BENCHMARKS.md#build-11--offline-comparisons) for numerical and delivery results.

The response to the side review keeps one playback profile, the advertised protocol window, 40 Mbps request, immediate display submission and the three-drawable policy. The receiver requests 2 MiB locally. The controller and feedback queues no longer depend on main-thread responsiveness for ordinary input. Keep on-screen overlays available when requested. Sharing gameplay, second controller mode, capture of gameplay, changes to macOS network settings and alternate presets are outside this build.

### Fresh Neon review of build 11

Gemini 4 Neon reviewed `4d11dc4` at extra-high reasoning. Its diagnostic recommendation was to test this preview with the fallback preserved. Its proposals included a 120 Hz request under native fullscreen, bounded trimming for large audio pulls, longer observation before audio clock corrections, a same-run dense versus selective comparison and an isolated matrix kernel.

The seven later [surface visits](BENCHMARKS.md#fullscreen-delivery) do order identically by off-grid interval count, interval RMS and missed deadlines. The first visit has zero off-grid intervals and misses every deadline. Two of the seven later interval p99 values were 25 ms, above the 20.875 ms bin seen at p95. These aggregates cannot identify a refresh mechanism. Test the [rate request](../Experiments/Presentation/README.md#fullscreen-refresh-request) directly.

The [selective runs](BENCHMARKS.md#selective-playback-and-matched-costs) show long tails on the mixed input. The 18.121 ms maximum is from the cooperative trial. The production maximum was 17.690 ms. Dense timings came from a separate idle window. No measurements of GPU frequency or live dirty-tile coverage establish clock scaling or a gameplay cost. Compare both policies in balanced, paced and unpaced visits before changing playback. The measured reduction in texture reads alone cannot separate memory cost, arithmetic and synchronization.

## Build 12 review

Four independent teams reviewed the same complete brief and frozen tree `a6d7fe76` at `9fc2d22`. Each lead reported two completed fresh reviewers. Extra-high effort was requested throughout. Some providers expose inherited settings only. Opus could not attest the effective effort. One earlier Neon run resumed after a quota interruption and was treated as supplemental evidence. The fresh Neon team counts once.

All four located the largest observed change after GPU completion. The recurring 8.33 ms spacing grid is compatible with several presentation paths. None of the measurements proves a mode switch. The earlier offline anomaly weakens a network-only explanation. One console-side hitch does not account for a sustained local timing shift.

| Team | Proposal checked | Decision |
| --- | --- | --- |
| Astra 6.3 | Match re-entry on the same renderer and check the audio cap, reversed minute-boundary callbacks and HDR reference | Reproduced the audio and accounting failures. Corrected the comparison metadata. Re-entry remains a lab task. |
| Fable 5.2 | Track overlay and color state and distinguish long video arrivals from long presentations | Two-second aggregate measurements, window samples and tapped receiver durations. No inference of overlay causation. |
| Google Neon | Shrink exact luma history, recover delayed audio routes and measure queue depth before resampling | Verified all code values and 360 full luma pictures. Fixed stale route data and retry exhaustion. No evidence of a consistent render speedup. |
| Opus 5.5 | Keep baseline UI quiet, measure the post-GPU change and repeat reference scoring near the observed bitrate | Keep immediate presentation and existing manual controls. Use automatic recording for baseline. Added a 10M reference encode. |

The direct callback tests outweighed recommendations to ship the large-pull cap unchanged. A recurring password prompt is unclassified. Time buckets and console prompt counts give clues without probing or migrating registration. No loss cap, rate change, early packet release, forced refresh, automatic fullscreen reset, alternative model or clock correction was enabled. See [evidence and limits](BENCHMARKS.md#build-12).

## Build 13 review · 2026-12-14

Four fresh independent reviewers received the same full brief and Git revision `c8d235510592a95549713bd530b9152fff616006` at extra-high reasoning. They reviewed the installed baseline. The Build 14 implementation and tests below came afterward. All four prioritized an external, authenticated IPv6 router check. None verified a reliable way to play from IPv4-only travel networks under the current constraints. See [routing evidence and conditions for revisiting each path](DECISIONS.md#build-14--reachability-before-console-access).

| Reviewer | Main challenge to the baseline | Follow-up |
| --- | --- | --- |
| Google Gemini 4 Neon | A travelling client cannot replace a home gateway. Test the router separately, handle endpoint choice, cancellation and packet bursts. | Kept the router test independent of pairing. Checked the private socket queue and isolated cancellation of pending dials. |
| Claude Opus 5.5 | Two missed probes can terminate home startup. Restore the full local budget before switching. Check the actual presentation path and packed PQ output. | Preserved seven local opportunities if away setup fails. Recheck direct after authentication. Keep packed PQ as a lab proposal. |
| Claude Fable 5.2 | The launch route can become stale and the tunnel may conceal fragmentation. Attribute post-GPU time before changing the renderer. | Refresh the pre-wake route and preserve home quality on a matching direct response. Defer MTU and composition changes until measured. |
| GPT-6.3 Astra | Separate authenticated reachability from discovery. Preserve early fallback, guard delayed configuration writes and compare actual displays. | Guard import and removal at commit time, test cancellation and fail closed on conflicting launch modes. |

### Findings verified against the baseline

- **Home startup.** Compare `52d8080:Sources/LumaDeck/Session/Attempt.swift` with `c8d2355:Sources/LumaDeck/Session/Attempt.swift` lines 87–115 and `Session/Away.swift` lines 142–146. An absent saved entry could end an on-link launch after two misses, or immediately with no usable route. The reviewers differed about delaying the first away attempt. An early lookup preserves travel startup, while resuming the remaining local budget and refreshing the route handles Wi-Fi joining. The tests exercise policy decisions. Actual timing during Wi-Fi association is unmeasured.
- **Router status.** The original `Away/transport.go` took the first eligible DNS result and could proceed after a UDP send without learning whether the peer answered. The candidate tries both families serially and requires the fresh device's completed handshake. Synthetic silent-first, wrong-peer and encrypted successes are in the [test record](BENCHMARKS.md#build-14-offline-checks).
- **Bursts and stop.** The original datagram pump ended both directions on any write error. A full queue on this Mac returned `ENOBUFS`. A pending TCP connection could hold up libchiaki while waiting for its dial timeout. Cancel the dial separately and preserve established pumps for orderly shutdown. A full libchiaki session through the router remains untested.
- **Import and metering.** Build 13 could modify Keychain before checking whether an asynchronous import was superseded. The candidate checks the operation first. Sample the network path at stream request time and conservatively budget an undetermined tunnel path. Real Keychain prompts and hotspot classification remain untested.
- **Open mechanisms.** The transport exchanged 1,420-byte payloads with a 1,380-byte virtual MTU. That leaves real path fragmentation, the negotiated media size, inner UDP queue loss and wake delivery unresolved. Do not discard large datagrams or change MTU based only on a loopback echo.

### Next presentation and quality tests

In the [Build 12 baseline](BENCHMARKS.md#build-12-live-baseline), GPU work averaged 6.83 ms and the following wait averaged 11.24 ms. First compare the production fullscreen hierarchy and a sole opaque Metal surface with identical pixels, balanced order, arrival phases and real presentation callbacks. A change in delay alone cannot identify the compositor mode. Check delivered fraction, the 25 ms deadline over all inputs, replacements and spacing before advancing. Test packed PQ separately only after readback agrees within one PQ code across darks, highlights and color. Time the bit-exact Strips renderer and isolated full-width matrix work under the same gate. No display trial, packed output, renderer switch or 2× claim follows from this review.

## Build 14 review · 2026-12-14 evening

Four fresh independent reviewers received the same full brief and Git revision `56c3685` at extra-high reasoning, read-only, each in its own checkout. The owner asked for lower delay, a better picture and a session that night. The brief held two session aggregates: the Build 12 baseline and the stalled 19:25 Build 14 session.

| Reviewer | Main proposals | Follow-up |
| --- | --- | --- |
| GPT-6.3 Astra | Isolate the wireless path. Take kernel receive timestamps to separate late packets from a late reader. Game Mode. Keep one packet more in reserve on recovery trims. Verify the display path and keep the renderer. | Display path verified and fixed. Game Mode tried and rejected. Receive timestamps and the audio reserve are open. |
| Claude Mythos 5.2 | Radio hygiene and a ping preflight. Game Mode. Read the display path from the Metal HUD. Derive the sender's pacing, then try a higher request. A 10-bit PQ drawable. | HUD read. Pacing confirmed. 80,000 kbit/s tried once. Packed PQ gave no benefit. |
| Claude Opus 5.5 | Network settings and an AirDrop check. Game Mode. Grow the audio cushion after underruns. HDR display settings and hide the pointer. Request 80,000 kbit/s with stop conditions. | Pointer hidden. AirDrop was already off. The rest as above. |
| Gemini 4 Neon | The 19:25 stalls are lossless radio blackouts of about 90 ms. Video socket service class. Fix the audio trim after a burst. Game Mode and throttle idle motion packets. Four stability fixes. Check direct display. Strips with matrix kernels as the bold idea. | Blackout reading supported by the later ping watch. See below for what was checked in source. |

**Agreement.** All four ranked the wireless link first for the stalled session and suspected AWDL without proof. Three derived or accepted the sender pacing of about 38 Mbit/s. All four proposed Game Mode. Two warned that turning display sync off would tear.

**What the measurements decided.** See [Build 15](BENCHMARKS.md#build-15--direct-display).

- Display sync off measured best and tore. The two warnings were right.
- The composited path came from the HDR metadata. No reviewer named that cause. Neon and Astra pointed at the window hierarchy, which made no difference. Mythos and Neon proposed packed PQ, which stayed composited.
- Game Mode, proposed by all four, doubled GPU time in heavy scenes and was removed.
- The console accepts a request above 40,000 kbit/s, as Opus and Mythos expected.

**Checked in source, not yet changed.**

- `takionsendbuffer.c` sets `should_stop` and signals without the mutex, so the sender thread can miss the wakeup and the join can hang. Real, narrow, in the pinned library.
- `videoreceiver.c` computes the lost count from 16-bit indices in a 32-bit subtraction. It can go negative at the wrap. Affects a counter only.
- `Audio.c` trims to one packet beyond the pull after a burst even while recovering. Three reviewers proposed a larger reserve there. Needs the offline audio suite before any change.
- Motion sensors are switched on for the controller and the feedback sender has no minimum interval, so a resting controller may send continuously. Rate not measured.
- Not checked: the texture cache flush, rumble deduplication, the reorder queue size and the receive path allocations.

## Stutter review · 2026-12-14 night

The owner saw stutter on the laptop in Build 15. Four reviewers (GPT-6.3 Astra, Claude Mythos 5.2, Claude Opus 5.5, Gemini 4 Neon, the last asked to go deepest on performance) each received the same brief, revision `1c11076` and a [240 s per-picture trace](BENCHMARKS.md#per-picture-trace-of-build-15--2327-to-2331). They reviewed read-only and judged independently. The claims below were re-run against the trace before being recorded.

**Agreed by all four, and verified.**

- Link stalls are the largest cause. The trace holds two AWDL periods, not one: the brief's "fast" window wrongly included the first.
- The stream carried 30 new pictures a second. The brief's 31 to 32 came from a size threshold that counted refinements as new.
- The slow display state is a fixed 120 Hz grid with a two-refresh pipeline, 14.5 ms later. It matches the windowed smoke run and the brightness-ramp bursts, not the composited HDR path of Build 14 and earlier.
- Hide the pointer again after it rests, with `NSCursor.setHiddenUntilMouseMoves`, never mixed with `hide` and `unhide`. The pointer as the trigger is an inference from the log, not proven.
- No public API reports the display path. Record a timing signature (share of odd 4.167 ms intervals, GPU end to screen) and never call it Direct.
- Report new pictures a second from the tile mask, so a 30-per-second game is told apart from the client.
- Do not turn display sync off, drop small pictures by size, or add the Game Mode keys back without knowing the cause of the slowdown.

**Found by one reviewer and verified.**

| Reviewer | Finding |
| --- | --- |
| GPT-6.3 Astra | A 50 ms arrival gap followed by a picture of about 150 kB, sixteen times outside the AWDL periods, with no packet loss recorded. Also: 84 of 86 GPU times above 16.7 ms followed a renderer idle gap above 40 ms. |
| Claude Mythos 5.2 | The fast path's "one step late" is a rule tied to the previous interval, and an early small picture costs the next new picture its slot (0% exact after a 2-step repeat, 89% after a 3-step repeat). |
| Claude Opus 5.5 | The same rule as a table of dead zones, and that the diagnostics overlay and trial badge probably force the slow state whenever they show. |
| Gemini 4 Neon | The same rule predicting 98.8% of fast pictures, a pass-by-pass GPU estimate (the six reconstruction passes are about 93% of the time), and that `ColorOutput` equality includes HDR metadata that the layer no longer uses, so a stream with changing SEI would run `DispatchQueue.main.sync` and invalidate reuse per change. |

**Disagreements, open until the lab decides.**

- *Evening out the GPU cost.* Neon proposes dropping selective reuse so every picture costs the same, and simulates exact spacing rising from 61% to 94% at 1.4 ms less delay. Opus, Mythos and Astra say never to make cheap pictures cost more. Mythos and Opus instead propose a 12.5 ms minimum hold for small pictures only.
- *Timed presentation.* Opus simulates `present(_:atTime:)` at source time plus 17 ms reaching 96% exact at no latency cost, if the panel accepts a waiting picture at the step it skips today. Mythos says a margin needs at least one step on every picture. Astra calls it high risk. All simulations assume panel behaviour nobody has measured.
- *The 50 ms hitches.* Console or game on one reading, recovery from loss on another. The trace has no picture types.

**Next.** A live check of the pointer change. A lab input that alternates full-change and near-identical pictures at 60 per second on the fast path, with arms for immediate presentation, a 12.5 ms minimum hold on small pictures, dense reconstruction and timed presentation. A second trace with picture types.

## Keyframe review · 2026-12-15

One seat, GPT-6.3 Astra, read-only at `1c11076` with the second per-picture trace, asked why the console sends unrequested keyframes. A web search by a separate agent ran alongside.

- **Verified in the trace:** keyframes of 156 kB or more cost two picture slots and smaller ones cost one, matching a sender that paces at its bitrate target. Eight of 15 keyframes took about twice the usual GPU time after the renderer had idled for over 40 ms.
- **Verified in source, not active in that run:** the library raises an advertised parity count of zero to one, so such a picture is reported as one lost packet. Upstream chiaki-ng removed this in its pull request 937. The recorder counted no zero-parity picture in the traced session.
- **Not found:** any client message that prompts the keyframes, or any public account of the cause. One upstream pull request states that the console does not send a keyframe on its own.
- **Web search:** no public account of unrequested keyframes at this interval and no reported fix. A Sony cloud-gaming encoder patent (US11344799B2) describes a scene-change detector that re-encodes a picture as an I-frame one period later and may skip pictures after an I-frame, which fits the skipped slot before each keyframe and the second slot after a large one; that the console's Remote Play encoder does this is an inference. A chiaki-ng issue (367) ties a periodic lag to the console's HDMI state, and press reports describe a PS5 stutter about every 8 s with VRR output on; neither mentions keyframes.
- **Proposed experiment:** a 60 to 75 s live run that records every outgoing congestion report, advertised parity, frame-index steps and picture types, at 40,000 kbit/s to see whether the two-slot threshold moves to about 78 kB.
- **Next step chosen:** one live run at the unchanged request with the reported loss logged per picture, split into a still scene, normal play and a still scene. Keyframes that stop in the still scene point at the encoder's scene-change detector; a reported loss before each keyframe points at the client.
- **Outcome:** the client reported no loss at any picture, and the keyframes persisted at 40,000 kbit/s and at 30 pictures a second. They came in light scenes and not on real camera cuts, so the scene-change reading of the patent does not fit as stated. The trigger remains unknown and is on the console.

## PSN review

2026-12-14. Four fresh reviewers at extra-high reasoning received the same full brief, frozen LumaDeck tree `302e805d` based on `c8d2355`, PS5 Remote `da5495ea` and upstream `f30da0aa`. This review supersedes the earlier identification of the working client as Sony RemotePlay. The [PS5 Remote comparison](../Experiments/PSN/README.md) records the trace and source locations. The additional tests and library changes came after review.

| Reviewer | Main finding | Verification and response |
| --- | --- | --- |
| Google Neon | A failed RUDP initialization or data offer can fall through because the upstream stop check exits only when cancellation is pending. Data negotiation holds the session mutex. | Verified in the pinned session source at lines 435–458 and 569–595. Fail both setup errors and allow stop during blocked data setup. Tested both failures and late completions after stop. |
| Claude Opus 5.5 | The installed executable matches the packaged PS5 Remote app except for signing differences. A PSN console request can wake before registration. | Compared the complete executable prefix up to the code signature. Enforce a previously chosen device before the request, then check the returned console identity before adopting the registration. |
| Claude Fable 5.2 | Initializer tests miss the blocking worker. PSN recovery cannot safely repeat the original wake-capable request. | Exercised stop and join on a running libchiaki session thread with network functions replaced. In the lab, reject validation, no-wake recovery, busy state, a previous wake and a new local answer. |
| GPT-6.3 Astra | A registration timeout can join while holding the mutex needed by a terminal callback. The remote handle and stop mutex outlive finalization. | Checked the registration and cleanup paths. Release the mutex around join, check worker creation, and destroy the remote allocation after cleanup. The offline test forces a late callback and checks the allocation with AddressSanitizer. |

**Consensus.** PS5 Remote and LumaDeck share the core PSN transport. An authorized connection can feed the same C callbacks without changing native video, audio or input. The GUI's sign-in and renewal rely on a third-party application secret. Neither the protocol source nor the local registration grants LumaDeck service access. No reviewer found a documented independent login and renewal flow, or an existing supported way to hand the live session to a different player. Preserve the installed PS5 Remote app and its saved sign-in.

**Superseded on 2026-12-14.** The owner later chose chiaki-ng's sign-in flow with client values entered in the app. See the [decision](DECISIONS.md#psn-sign-in--2026-12-14).

**Differences resolved.** The executable comparison identifies the packaged build with high confidence. It cannot prove a clean source tree at link time. The owner reports working PSN play. That makes PS5 Remote the relevant connectivity baseline, but the screenshot and executable do not establish the exact route or coverage on other hotspots. A helper or an in-process port of the player into PS5 Remote would still depend on its login. The implementation uses PS5 Remote's actual order of initialization, then control setup, then session-thread registration and data setup. The lab leaves the live route disabled. See [offline results and open questions](BENCHMARKS.md#psn-control-sequence).

### Native sign-in follow-up

After the four-model review, an independent read of the integrated source at `18cf5f1` raised four issues. All four were checked against the implementation. The [offline tests](BENCHMARKS.md#psn-sign-in-and-connect) cover the changes.

- Keep a confirmed registration mismatch distinct from a connection timeout. Retire only the offending link after join, including a mismatch racing stop. Require a new selection before requesting that console again.
- Make device listing cancellable before a native session exists. Check the stop flag during transfer and after the result. Test both sign-in and setup boundaries without a service call.
- Preserve a rotated refresh grant during a temporary profile outage. Still require an account match before handing off any access.
- A router fallback failure must preserve the PSN sign-in suggestion. A successful fallback may proceed.

The review did not issue or validate application access. The independent sources above cannot establish PlayStation's support for the native-client exchange.

## PS5 Remote sign-in review

2026-12-14. Four new reviewers independently received the same scope at extra-high reasoning. The frozen inputs were LumaDeck `253ae70a`, PS5 Remote `da5495ea`, pinned chiaki-ng `f30da0aa` and the [public source snapshot](https://github.com/chiaki-ng/chiaki-ng/tree/43728af2e639fecb8a7af1cd68c29820a40de973). All four found that LumaDeck can use the existing libchiaki transport. None identified a documented registration method or supported handoff that would give LumaDeck independent PSN Remote Play authorization.

| Reviewer | Finding and verification |
| --- | --- |
| Google Neon | The real notification loops can return with a lock held, unlock twice or retain offer resources. The [new harness](../Experiments/PSN/lifecycle.c) reproduced these paths and a console identity error that could return success. The pinned patch covers them. |
| Claude Opus 5.5 | Two direct misses could select PSN on a slow home network. The injected PS5 answering on probe four originally got a 12 Mb/s PSN request. With the revised budget it gets a 40 Mb/s local request. Byte-limited labels now allow up to 128 UTF-8 bytes. |
| Claude Fable 5.2 | Temporary service failures could suppress all local recovery. The route decision now allows wake-disabled recovery on temporary failure and preserves a terminal result after a console request. The lobby offers a passive action after a completed search. |
| GPT-6.3 Astra | A late cancellation could discard a completed rotation. The test reproduced a lost replacement. Commit the replacement only to the original, still-current record before honoring cancellation. A removed record stays removed. |

**Disagreements checked.** The GUI contains both an embedded view and an external browser. The [macOS dialog](../Experiments/PSN/README.md#connection-sequence) and the owner's description identify the external browser and manual return in this case. The PS5 Remote source also has a conditional PSN auto-connect timer at `qmlbackend.cpp` lines 433–450. The owner's preferences were never inspected. Whether the timer actually fired remains unknown. A player launcher or login broker would fail the owner's standalone requirement. Settings links only. An explicit **Link and Connect** confirmation in the lobby can start a fresh attempt.

At review time the URL shape, PKCE, host restrictions, self-profile endpoint and renewal in the [native client](../Sources/LumaDeck/PSN/Authorization.swift) were assumptions pending an issued contract. The client was later rewritten to chiaki-ng's flow. See the [decision](DECISIONS.md#psn-sign-in--2026-12-14). No request to PlayStation tested either version. No private service policy can be inferred from public documentation alone. See the [test boundaries](BENCHMARKS.md#native-psn-setup-and-cancellation).
