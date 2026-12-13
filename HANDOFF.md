# Handoff · 2026-12-13

Branch `main`, 0.1.0 build 3. A private, standalone preview is installed in `~/Applications/LumaDeck.app`. The last targeted status check verified the PS5 in rest mode. Coordinate with the owner again before any further live work. Avoid launching the app normally during development because it attempts to connect automatically.

## What to try next

1. When the owner is at the Mac, start the installed app normally with the console free. Allow Local Network access for LumaDeck if prompted. If needed, check Privacy & Security → Local Network, then press ⌘K. **The registration is already saved.** Leave the original client, preferences and Dock intact.
2. Verify an ordinary launch can reach the console and enter fullscreen. The validation executable succeeded, but the independently launched app exhausted its retry budget before receiving a response. The pairing was loaded. LumaDeck was absent from the Local Network list and the system prompt was inaccessible to automation. Local Network access is the first thing to check. Its exact state was not established.
3. Check audio with ⌘I, listen to startup, then check the controller, disconnect, reconnect, quit, drift and route scenarios in [TESTING.md](TESTING.md). ⇧⌘D disconnects without sending rest. Explicit connected ⌘Q requests rest. Do not test during gameplay.
4. Continue [qualification](BENCHMARKS.md) at idle. Keep Spatial as the default pending matched visual, timing and thermal evidence. Advanced uses the mixed-precision 16-channel model. Adaptive is optional and experimental.

## Verified

- The signed arm64 bundle has a distinct identifier, `app.lumadeck.local`. The installed executable matched the release package byte for byte. Standalone launch and the unpaired interface were exercised. The old installation and its Dock workflow were preserved.
- An owner-authorized test used the existing local registration for the selected console. The app matched standby, requested wake, connected, received hardware-decoded 1920×1080 P010 PQ video and PCM, and displayed frames. Controller input was disabled. After receiving video it saved and read back an independent Keychain entry. No new Link Device code was needed. The app called its intentional quit handler and a separate status check verified standby using just the saved pairing.
- There was one startup audio underrun. The counter stayed at one in the later sample. An audio callback establishes PCM delivery. It cannot establish audible playback, A/V sync or drift.
- Build 3 passed a final full offline check with 54 XCTest cases. Installed and freshly packaged smoke runs passed for Direct, Spatial and Advanced. Integrated checks passed 15 native neural comparisons, 16 Core ML checks, MetalFX extended-range patches, 34 GPU equality and 19 context cases. The offscreen integration check passed all 120 decoded frames per fixed mode including clean aperture and HDR10 metadata.

## Fixes and open risks

Independent review identified startup callback ordering, lost prewarm completion, stale login prompts, permission-sensitive retries, unbounded decoder admission, media stalls and cancellation teardown. The code addresses these cases. The pinned dependency build joins the congestion worker before closing its transport on handshake cancellation. Fault injection on a real console remains open.

The first HDR check observed missing mastering and content-light metadata. The fallback now snapshots in-band SEI per picture before asynchronous decode, preserves compressed bytes and honors valid Core Video attachments. Tests include truncated messages. The Apple lab resolves a physical path for its Swift module cache.

- A screen-sized synthetic trial passed callback accounting for immediate Spatial and Advanced and for display-link-gated Spatial. Two timing preflights failed because of other activity. Cold launches skipped or replaced some images. Review [measurements](BENCHMARKS.md) before making performance claims. Long gameplay, perceptual parity, actual ANE placement, energy and thermal behavior remain open.
- Link Device, restricted screens, already-awake startup, physical DualSense input, intentional leave-on disconnect, actual keyboard-driven rest and network-loss recovery need interactive verification.
- The replay reader expects a bounded Annex B stream with AUD and low-delay pictures. Output geometry assumes a full visible surface. The client saves one private IPv4 address and console identity. A changed address currently requires pairing again.
- Trigger feedback covers a subset of shapes at standard intensity. Touch at exact center can resemble a lift. Rumble is approximate. See [Sony's macOS haptics limitations](https://www.playstation.com/en-us/support/hardware/pair-dualsense-controller-bluetooth/). No microphone or internet mode.

Read [architecture](ARCHITECTURE.md), [decisions](DECISIONS.md), [experiments](EXPERIMENTS.md) and [roadmap](ROADMAP.md) before changing scope. Use `Scripts/check.sh` for a full offline pass when its brief windows will not interrupt other work. Never commit private logs, footage, identifiers or credentials.
