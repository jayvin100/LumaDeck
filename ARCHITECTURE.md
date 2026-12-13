# Architecture

The app runs natively on arm64. Its only intended network peer is one paired PS5 on the LAN. The GUI and diagnostics do not have a PSN or internet mode.

## Ownership and data flow

1. `Application` on the main actor owns a single AppKit window and SwiftUI lobby, session state, gamepad, selected quality and telemetry. `SessionMachine` is a deterministic reducer with attempt IDs. Setup operations have separate cancellation tokens. Media generations change on start and retirement. An offline launch bypasses saved registration and blocks pairing and connection.
2. `Pairing` validates the supplied private IPv4 address, eight-byte account ID and linking code. A local registration goes to a dedicated Keychain item. Credentials are never command arguments. Only the explicit local adoption check can read a matching PS5 Remote registration. That path requires the owner-supplied console selection and validates its identity and standby state first. It saves only after connection and decoded video, without accessing the old login PIN or writing the source preferences.
3. `Attempt` owns a serial control queue. `CTransport` hides a pinned libchiaki session. A targeted unicast probe must match the saved address and console identity before play or wake. Wake permission belongs to a fresh explicit connect or launch. Recovery retries never issue wake. The app asks for 1920×1080, 60 Hz, HEVC HDR and 40,000 kbps. Verify the negotiated format on the actual stream.
4. Video arrives as borrowed Annex B headers or access units. The parser stages VPS/SPS/PPS for the next random access picture, copies compressed NALs to a length-prefixed block and preserves SEI and multislice data. The live callback has no source PTS. This path assumes low-delay decode order. An asynchronous hardware-only VideoToolbox session requests two-plane 10-bit IOSurfaces. Four outstanding submissions bound decoder pressure. A 250 ms admission timeout fails the session. A monotonic publication check prevents old frames replacing newer output.
5. The render worker owns one command queue and one in-flight GPU slot. The newest decoded image replaces any unsent image. Arrival triggers work even on a 120 Hz display. There is no artificial interpolation or repeat work on display ticks. The layer supplies a synchronized drawable. `VideoPlanes` holds the pixel buffer and both Core Video wrappers through GPU completion. No CPU copy of decoded pixels is requested by the app.
6. `VideoColor` uses image attachments, per-picture snapshots of static HDR10 SEI and format extensions. P010 maps as R16Unorm and RG16Unorm. Neural scaling works on nonlinear luma codes before range expansion. A single final Metal pass samples luma and siting-adjusted chroma, applies the YCbCr matrix and transfer function, and writes linear RGBA16Float. PQ uses 100 nits per EDR reference-white unit, display metadata where supplied and system tone mapping. Missing transfer is treated as SDR. Unsupported tags fail explicitly. Clean aperture and display tone mapping need validation with real console frames.
7. libchiaki's Opus decoder supplies borrowed interleaved PCM. The C single-producer/single-consumer ring holds at most 8,192 frames. The Core Audio render callback pulls samples, outputs silence if starved, and trims stale backlog. A separate control queue handles routing. No continuous audio clock correction has been qualified.
8. Game Controller callbacks build snapshots of buttons, analogs, contacts and motion. Ordinary rumble maps to Core Haptics where available. Three adaptive trigger patterns map to Apple APIs. Unknown effects and reduced intensity clear resistance. No raw USB backend or high-definition haptic audio is implemented.

## Shutdown and recovery

The main actor only dispatches effects. A live worker is never joined in its own callback. A user-issued ⌘Q may request console rest only while connected and not stale. C checks the current phase again. The request is best effort, with no positive rest acknowledgement. System termination, cancellation, sleep and network failure stop without rest. The worker stops, joins, finalizes C objects, then drains the media pipeline and returns a stopped event. Recovery delays are 1, 2, 4, 8 and 12 seconds. A media watchdog handles silent loss and missing pictures except during content restrictions.

Startup reconciles the first decoded frame, connected event and content restrictions in either order. Switching health or render generations invalidates stale callbacks. `MTLDrawable.presentedTime` is counted separately from command completion. See [BENCHMARKS.md](BENCHMARKS.md).

## Source map

| Boundary | Code |
| --- | --- |
| App lifecycle and UI | [Application](Sources/LumaDeck/App/Application.swift), [Shell](Sources/LumaDeck/App/Shell.swift) |
| Pure lifecycle and I/O | [Session](Sources/LumaDeck/Session), [transport ABI](Sources/CTransport/include/CTransport.h) |
| AV and input | [Video](Sources/LumaDeck/Video), [Rendering](Sources/LumaDeck/Rendering), [Audio](Sources/CAudio), [Controller](Sources/LumaDeck/Controller) |
| Instrumentation | [Metrics](Sources/LumaDeck/Metrics), [standalone experiments](Experiments) |
