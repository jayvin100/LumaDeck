# Handoff · 2026-12-13

Branch `main`, 0.1.0 build 5. The standalone preview is installed in `~/Applications/LumaDeck.app`. The owner confirmed normal launch to an awake console, game video and working controls. A coordinated one-minute check saved successfully. The owner noticed problems with both audio and video. Session results stay local. Coordinate with the owner again before any further live work. Avoid launching the app normally during development because it attempts to connect automatically.

## What to try next

1. Reproduce bursty delivery and audio starvation offline. Verify queue behavior and the visibility of the measurement badge. Keep the existing registration, original client, preferences and Dock intact.
2. Compare the [three reconstruction approaches](Experiments/Challengers/README.md) at matched output size and score actual presentations under irregular arrivals. Verify image quality separately.
3. Check audio with ⌘I, listen to startup, then check the controller, disconnect, reconnect, quit, drift and route scenarios in [TESTING.md](TESTING.md). ⇧⌘D disconnects without sending rest. Explicit connected ⌘Q requests rest. Do not test during gameplay.
4. Continue [qualification](BENCHMARKS.md) at idle. Use one playback path with the intact 16-channel model. No model or quality options in the app. Use the named fixed controls only for offline regression work. Use fresh agents with identical briefs for council reviews.

## Verified

- Build 5 passed 72 offline tests and installed with a verified signature and executable match. A fresh review found a race between measurement start and frame admission and an insufficient fixed completion wait. The app now arms under the telemetry lock and allows a bounded drain before saving. The owner could not see the countdown during play even though the report saved.

- Build 4 passed 61 offline tests, all 15 native and 16 small Core ML checks, 34 GPU equality and 19 context cases. The packaged replay decoded 120, presented 117, replaced two and skipped one. The four screen-sized accounting checks passed with arrival and link scheduling on the mixed and scrolling clips. Callback accounting does not qualify cadence.
- [The independent reviews](COUNCIL.md) cover one common snapshot. The single playback path matched dense reconstruction on all 240 decoded images including final RGB. [Measurements](BENCHMARKS.md) show lower mixed mean GPU time, slow returns to motion and no established 2× gain at comparable quality. The lab has separate Core ML, two Winograd, MetalFX and single-pass cubic trials.
- The installed build 4 signature and executable match were verified. It includes only the 16-channel shader, mask logic and video compositor. All four legacy mode arguments failed closed. Cold windowed replays presented 115 of 120 mixed and 117 of 120 moving pictures. Each decoded 120 with zero failures. The missing pictures were accounted for as replaced or skipped. The previous preview remains in the installer's local rollback directory.
- The signed arm64 bundle has a distinct identifier, `app.lumadeck.local`. The installed executable matched the release package byte for byte. Standalone launch and the unpaired interface were exercised on build 3. The old installation and its Dock workflow were preserved.
- In build 3 an owner-authorized test used the existing local registration for the selected console. The app matched standby, requested wake, connected, received hardware-decoded 1920×1080 P010 PQ video and PCM, and displayed frames. Controller input was disabled. After receiving video it saved and read back an independent Keychain entry. No new Link Device code was needed. The app called its intentional quit handler and a separate status check verified standby using just the saved pairing.
- Build 3 had one startup audio underrun. The counter stayed at one in the later sample. An audio callback establishes PCM delivery. It cannot establish audible playback, A/V sync or drift.
- Build 3 passed a final full offline check with 54 XCTest cases. Installed and freshly packaged smoke runs passed for Direct, Spatial and Advanced. Integrated checks passed 15 native neural comparisons, 16 Core ML checks, MetalFX extended-range patches, 34 GPU equality and 19 context cases. The offscreen integration check passed all 120 decoded frames per fixed mode including clean aperture and HDR10 metadata.

## Fixes and open risks

Build 4 rejects conflicting launch arguments and enforces fresh wake and presentation evidence for validation. It checks visible presentation progress separately from decode, retries connected decoder failures without waking, tags renderer failures by generation and enqueues neutral input before retiring the attempt. The overlay now reports video throughput, loss, recovery and audio consumption. Exercise these paths on the console during the next coordinated window. The retry budget is still five per explicit connect.

Earlier review identified startup callback ordering, lost prewarm completion, stale login prompts, permission-sensitive retries, unbounded decoder admission, media stalls and cancellation teardown. The code addresses these cases. The pinned dependency build joins the congestion worker before closing its transport on handshake cancellation. Fault injection on a real console remains open.

The first HDR check observed missing mastering and content-light metadata. The fallback now snapshots in-band SEI per picture before asynchronous decode, preserves compressed bytes and honors valid Core Video attachments. Tests include truncated messages. The Apple lab resolves a physical path for its Swift module cache.

- Before build 4 a screen-sized synthetic trial passed callback accounting for immediate Spatial and Advanced and for display-link-gated Spatial. Two timing preflights failed because of other activity. Cold launches skipped or replaced some images. Review [measurements](BENCHMARKS.md) before making performance claims. Long gameplay, perceptual parity, actual ANE placement, energy and thermal behavior remain open.
- Link Device, restricted screens, complete DualSense coverage on both transports, intentional leave-on disconnect, actual keyboard-driven rest and network-loss recovery need interactive verification.
- The replay reader expects a bounded Annex B stream with AUD and low-delay pictures. Output geometry assumes a full visible surface. The client saves one private IPv4 address and console identity. A changed address currently requires pairing again.
- Trigger feedback covers a subset of shapes at standard intensity. Touch at exact center can resemble a lift. Rumble is approximate. See [Sony's macOS haptics limitations](https://www.playstation.com/en-us/support/hardware/pair-dualsense-controller-bluetooth/). No microphone or internet mode.

Read [architecture](ARCHITECTURE.md), [decisions](DECISIONS.md), [experiments](EXPERIMENTS.md) and [roadmap](ROADMAP.md) before changing scope. Use `Scripts/check.sh` for a full offline pass when its brief windows will not interrupt other work. Never commit private logs, footage, identifiers or credentials.
