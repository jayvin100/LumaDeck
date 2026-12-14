# Decisions · 2026-12-13

## 1. Native Swift and a replaceable C boundary

Use AppKit for the window, lifecycle and Metal surface, SwiftUI for the lobby, Swift for orchestration, and C for the protocol ABI and real-time audio. SwiftPM builds the binary in Swift 5 language mode using the installed Swift 6.4.2 compiler. Sendable declarations over native resources rely on documented queue confinement. Strict Swift 6 language mode is follow-up work.

Two independent architecture assessments favored this design. No Rust compiler was found on PATH. A Rust static library would require another toolchain, callback boundary and shutdown protocol without moving the measured workload off the GPU. [chiaki-rust](https://github.com/murilex07/chiaki-rust) did not establish Apple Silicon live-play maturity. [Bakery](https://github.com/TheMuffinMann324/bakery_ps_stream) also wraps native code. Revisit Rust when it eliminates an evidenced subsystem problem. Objective-C++ remains viable for isolated tests.

## 2. Separate identity and minimal upstream footprint

Use the standalone LumaDeck repository, `app.lumadeck.local`, the user Applications directory and a new Keychain item. Link Device pairing is available. A later owner-authorized live test added an explicit compatibility path for an existing local registration. Normal launch uses only LumaDeck's Keychain item. Local Git archive export plus an isolated CMake tree preserves the original checkout and avoids its generated package data. Source pins, license texts and the cancellation and audio recovery changes in the build copy are recorded in [the notices](THIRD_PARTY_NOTICES.md). Qt, FFmpeg decoding, libplacebo, Vulkan and MoltenVK are absent from this application. FFmpeg remains an offline fixture tool.

## 3. Control-plane correctness before optimization

The earlier fork's retry join is important. Match the lifetime guarantee with a distinct worker per attempt. The current upstream emits quit before the worker returns. A separate parameter-set header can arrive before the prior frame is flushed. Neither boundary can be inferred from GUI state. Use independent reducer, transport and decoding tests. Explicit connected Quit owns rest intent. A Mac wake requires deliberate reconnect to avoid turning on the console unattended.

## 4. One playback renderer

Build 3 exposed the two model sizes as player choices. The owner clarified that everyday play should have one profile. Build 4 ignores old quality preferences, has no quality menu and uses the full 16-channel model. The lighter model and dense 16-channel reference compile only in separate labs. The installation omits the lighter weights and the adaptive experiment is test-only. The checkerboard failure motivated mixed precision in the first and last kernels. Arrival-driven work and a newest-frame mailbox bound latency while preserving compressed picture dependencies. Compare display-link pacing using measured presentation deadlines before replacing this path.

Use runtime Metal source compilation because the optional command-line Metal component is absent. Prewarm shaders on the rendering worker before playing. Luma scaling is only one contributor to visual quality. Bilinear chroma and final resampling are the initial baseline. Evaluate alternate filters on matched moving material.

## 5. Keep experimental features isolated until they earn adoption

Whole-frame comparisons, Core ML inference, Winograd convolutions and MetalFX have standalone implementations. The production candidate compares only inputs to the luma model and still composites every image. Its dependency radius and exactness checks are documented in [the neural lab](Experiments/Neural/README.md). Queueing costs and color integrity must be compared in a full pipeline. No adaptive decision can treat a thermal pressure category as a temperature or a device preference as proof of execution. See [experiments](EXPERIMENTS.md).

## 6. Recover from packet bursts before changing clocks

Build 5 could trim a newly arrived batch immediately before an output pull, then starve on the next producer gap. [Offline tests](BENCHMARKS.md#build-6--audio-recovery-and-presentation-checks) reproduced this cycle. Build 6 judges excess backlog after accounting for the current pull. A short pull begins a bounded refill interval, and subsequent bursts have one packet of extra headroom. The nominal start threshold is unchanged. Queue peaks and silence during initial recovery can increase. Listen for this trade-off during the next live test. Keep the slow clock correction experiment isolated.

The owner also saw uneven video. Separate compressed arrival, decoded callback, wait-related replacement and drawable timing before changing presentation policy. The renderer still uses the same network and immediate submission. The three cheaper reconstructions had higher overall error against the independent synthetic original.

## 7. Recover sound within the current packet and measure remaining gaps

Build 6 could hand Opus an empty unit while the same packet contained a usable copy. [The pinned receiver change](Scripts/audio-recovery.patch) visits earlier copies in sequence and defers concealment when the missing unit could still be ahead in that packet. It adds no wait for a later packet. Keep haptics in their original order. The output callback smooths interruptions in place without increasing prefill. Count concealment, absent decoder output and output clock jumps separately. Check for overlapping video and audio gaps before attributing a problem to one stage.

The owner ran several consecutive trials. Keep the latest five live reports together under one atomic replacement, with a separate file for replays. Preserve existing top-level fields for the newest result. The test report retains aggregate counts only.

In immediate playback, defer neural encoding until the renderer has accepted a drawable. Encoding a superseded frame could invalidate a good reference and cost a full redraw. Keep split submission and minimum-duration presentation in the lab until both latency and delivery qualify.

## 8. Use matched pictures to diagnose uneven motion

Delivery was high across later build 7 trials, yet frame spacing and latency still varied. A marginal count of input gaps and another of display gaps cannot tell whether both describe the same pictures. Build 8 uses source order to compare adjacent intervals. It also joins asynchronous GPU and screen callbacks in a bounded table only during an explicit measurement. Positive wait intervals enter fixed-size histograms. Check the number of timing samples before interpreting the result. Keep the scheduled target, refresh preference, reduced drawable depth and split GPU submissions in the offline lab. [The initial comparisons](BENCHMARKS.md#build-8--frame-spacing) did not establish consistent improvement at matched latency and delivery.

## 9. Make statistics continuous and keep installation identity stable

The owner wants an entire play session available for analysis without stopping to start each measurement. Keep a per-launch directory and one aggregate per roughly 60 seconds. Use a serial writer, fixed-size timing summaries and a short callback drain. A separate optional manual measurement keeps its previous behavior. Preserve partial sections on exit and mark incomplete accounting. The archive grows with time played. It stores no pictures, sound, device addresses, account information or controller events.

Earlier ad hoc signatures changed with the executable. The owner reported repeated password prompts when opening updated builds. The exact dialog was not identified. Keep the registration in Keychain. Install using a valid personal Apple Development identity. Verify the app identifier and signing team, and require the new and previous signed builds to satisfy each other's designated requirements. Select only a unique matching personal team and stop the installation if it cannot be established. The first migration from an ad hoc build can still require owner authorization. Keep all identity metadata local. See [Apple's signing guidance](https://developer.apple.com/library/archive/technotes/tn2206/_index.html) and [Keychain access choices](https://support.apple.com/en-gb/guide/mac-help/kychn002/26/mac/26).

## Build 11 · shared receive path and renderer

Use one receive-buffer request local to the UDP socket. Leave the advertised protocol window, requested bitrate and congestion cap alone. The [linked counter](Scripts/transport-feedback.patch) applies a 16-bit source clock and counts distinct datagram starts under the report lock. Do not infer missing datagrams when widths or spacing disagree. This leaves some loss uncertain during grouping changes. Re-evaluate the estimate on actual traffic before changing source quality.

Bind input callbacks to one session on a dedicated serial queue. Retire the attachment and submit neutral before stopping the session. Promote only the pinned transport receive and feedback pthreads. Keep the Opus and video path ordered. The new per-section counters measure how much of each audio gap video processing could explain. A long callback can include time the system suspended the thread.

Maintain one in-flight GPU slot. Transfer an already acquired drawable once to the latest compatible picture before neural encoding. Split reconstruction remains a lab option and drains any work already submitted. A changed color space or HDR metadata requires a new drawable. Record superseded, cancelled and delivered pictures separately. Keep the 1 ms audio transition continuous across short callback tails. Leave clock correction and alternate final color filters in the lab pending stronger evidence.

## After Build 11 · refresh and audio

Keep presentation on arrival without a display link. An explicit 120 Hz request [increased missed deadlines](BENCHMARKS.md#fullscreen-refresh-request) on both clips. The reported display mode does not guarantee fixed refresh. Keep the new request in the standalone lab.

Bound the audio backlog threshold by the ring size while protecting prefill. This keeps a large output pull from disabling catch-up before a rejected burst. Preserve the existing overrun flush for an actual discontinuity. Requiring longer evidence for clock correction eliminated false adjustments in the simulated matched-clock runs but allowed more starvation with large drift. Keep correction out of playback.

## Build 12 · preserve presentation behavior while measuring its delay

Keep one full-width reconstruction path. Store previous luma codes in 16 bits, independently verified for both normalized input formats. Prefer actual presentation reports and bounded two-second summaries with observed window state. Join the interval across minutes only when the previous section drains. The 25 ms response deadline and frame spacing are separate measurements.

Avoid automatic interventions from a single unclassified timing change. A later offline comparison should retain the same layer through repeated fullscreen entry, test UI disturbances separately and measure recovery. Hold changes to packet release until observed waits distinguish buffered video from upstream arrival gaps. Audio recovery protects grouped-packet headroom on large pulls and discards obsolete output on a route restart. The nominal Mac speaker threshold stays unchanged.

## Build 13 · automatic private connection

Use the existing Remote Play registration and one renderer over two ways to reach the same console. Try the paired console first on any network. A Wi-Fi label cannot establish location. Only a matching status response can authorize a session or wake. Use a per-application tunnel after a miss to cover the case where the remote Wi-Fi uses the same address range as home. No Sony app handoff, browser credentials, port mapping, admin privileges or system-wide VPN changes.

A private router endpoint prevents successful direct inbound play. Fail early, identify CGNAT separately, and retain the previous saved entry when import fails. Router reachability, carrier restrictions and live delivery remain open. A tunnel request is a starting budget. The new transport and the one-profile renderer are independent.
