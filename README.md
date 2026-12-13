# LumaDeck

A personal Apple Silicon PS5 Remote Play client for a local network. The 0.1 build pairs independently, decodes low-delay HEVC in VideoToolbox, scales luma in Metal, and outputs extended-range RGB to a native macOS window. The offline lab uses the same decoder and renderer as live play.

**Status** · Build 12 is installed and verified offline. It keeps the single 16-channel renderer and halves the memory for its previous luma image. It improves audio recovery when the output device changes and records short, local timing summaries automatically. In the [first sustained Build 12 check](BENCHMARKS.md#build-12-live-baseline), the owner reported smooth motion, good sound and no password prompt. Longer sessions and repeat launches remain open. No gameplay or credentials are saved by the recorder.

Across two synthetic fullscreen visits with the app's regular settings, all 4,320 frames displayed and 88.5% arrived within 25 ms. [Paired rendering tests](BENCHMARKS.md#hq-and-native-render-cost) measured about half the offscreen render time of the original HQ + Advanced shader configuration. No measured claim yet for button-to-display latency, sustained power or perceived parity. See [the handoff](HANDOFF.md).

## Play

Open `~/Applications/LumaDeck.app`. If macOS asks whether LumaDeck can find devices on the local network, choose **Allow**. With a saved registration, the app tries to connect automatically. If the first attempt times out, check System Settings → Privacy & Security → Local Network for LumaDeck, then try **Connect** (⌘K). If there is no registration, choose **Pair PS5**. Enter the console's private IPv4 address, the Base64 representation of the eight-byte PSN account ID, and the eight-digit Link Device code shown in PS5 Settings → System → Remote Play. The linking code and account ID stay out of saved settings. The app stores its registration locally in Keychain. A changed DHCP address requires pairing again in this build.

On subsequent launches LumaDeck checks the saved address and console identity. It requests wake on standby, connects, and enters fullscreen after receiving video. Use the Session menu for explicit control.

| Action | Shortcut |
| --- | --- |
| Connect | ⌘K |
| Disconnect and leave console on | ⇧⌘D |
| Quit and request rest if still connected | ⌘Q |
| Toggle diagnostics | ⌘I |
| Measure 60 seconds during playback | ⌘B |
| Open a raw offline replay | ⌘O |

Only the app's explicit Quit action requests rest. Use **Disconnect and Leave Console On** before quitting if the console should stay awake. System termination, sleep, window close and link loss leave it on. Reconnect manually after Mac sleep.

**Live statistics** start automatically when connected. Check the **Video** menu for recording status and the number of sections saved. Each launch gets a local folder under `~/Library/Application Support/LumaDeck/PlaybackSessions`. Sections last about a minute. Disconnecting or quitting saves the final partial section. The reports contain aggregate performance data only. There is no gameplay, microphone, audio or controller recording. The app keeps these files until you remove them.

For a separate [one-minute check](TESTING.md#one-minute-check), choose **Video → Measure 60 Seconds of Playback** (⌘B). The last five manual live measurements stay separate from automatic sessions. Play uses a single native Metal renderer with the intact 16-channel FSRCNNX model. No preset choice is required or saved. It reuses unchanged neural luma regions and recomposes every frame with the current chroma and HDR data. The app bundle ships one model. Other implementations compile only in separate offline experiments. See the [council review](COUNCIL.md) and [performance record](BENCHMARKS.md). Matching a neural model alone does not establish visual parity with the old client.

## Build on the target Mac

Requires macOS 27.2 or newer on arm64, Xcode 27.2 including command line tools, Homebrew at `/opt/homebrew`, CMake, Ninja, pkg-config, Python 3 and the dependency versions in [Scripts/deps.sh](Scripts/deps.sh). FFmpeg with libx265 and ffprobe are needed only to generate fixtures. No root access is used.

```sh
Scripts/deps.sh
Scripts/neural.sh
swift test -j 4
Scripts/package.sh
Scripts/install.sh
```

The first dependency build fetches pinned upstream sources and Python protobuf inside ignored `.deps`. To export the same objects from a local clone with initialized submodules, set `CHIAKI_SOURCE` to its absolute path. The app links its third-party dependencies statically. Its bundle includes native shader source and notices. Normal launch never imports another app's preferences. A separate, explicit compatibility path can adopt one matching local registration during owner-coordinated validation. See [TESTING.md](TESTING.md). Packaging signs the offline copy ad hoc. Quit the installed preview before upgrading. Installation selects a valid Apple Development identity for the matching personal team and checks the previous signed build's requirements. Run `Scripts/sign-local.py --dry-run` to check availability. When moving from the earlier ad hoc builds, macOS may ask once to let LumaDeck use its own saved registration. Review the app and item in the system prompt. Choose **Always Allow** only for that expected request if you want continuing access.

For a console-free session use `open -n ~/Applications/LumaDeck.app --args --offline`. [Testing](TESTING.md) covers the generated replay, correctness checks and test boundaries. See [architecture](ARCHITECTURE.md), [decisions](DECISIONS.md), [experiments](EXPERIMENTS.md), [performance history](BENCHMARKS.md) and [roadmap](ROADMAP.md).

The source is AGPL-3.0-only with the additional OpenSSL permission in [COPYING](COPYING). FSRCNNX shaders and weights © 2017–2021 igv, LGPL-3.0-or-later. See [third-party notices](THIRD_PARTY_NOTICES.md).
