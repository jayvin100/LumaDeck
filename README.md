# LumaDeck

A personal Apple Silicon PS5 Remote Play client for a local network. The 0.1 build pairs independently, decodes low-delay HEVC in VideoToolbox, scales luma in Metal, and outputs extended-range RGB to a native macOS window. The offline lab uses the same decoder and renderer as live play.

**Status** · Build 7 is installed and completed a coordinated live measurement. Normal launch, gameplay and controls worked on build 5. The owner still heard crackling and saw uneven motion on build 6. Build 7 recovers available audio copies before asking Opus to fill a gap and smooths abrupt changes in sound. Audio underruns and uneven motion remain open. The receiver recorded simultaneous gaps in audio and video delivery. Build 3 previously verified wake, hardware-decoded P010 PQ video, PCM delivery and return to rest. A quality-preserving 2× speedup and sustained performance remain unproven. See [HANDOFF.md](HANDOFF.md) for the remaining acceptance work.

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

**Video** contains diagnostics, measurement and fullscreen controls. For a [one-minute check](TESTING.md#one-minute-check), choose **Measure 60 Seconds of Playback** on the Mac. The last five live measurements stay on this Mac as aggregate counters. Play uses a single native Metal renderer with the intact 16-channel FSRCNNX model. No preset choice is required or saved. It reuses unchanged neural luma regions and recomposes every frame with the current chroma and HDR data. The app bundle ships one model. Other implementations compile only in separate offline experiments. See the [council review](COUNCIL.md) and [performance record](BENCHMARKS.md). Matching a neural model alone does not establish visual parity with the old client.

## Build on the target Mac

Requires macOS 27.2 or newer on arm64, Xcode 27.2 including command line tools, Homebrew at `/opt/homebrew`, CMake, Ninja, pkg-config, Python 3 and the dependency versions in [Scripts/deps.sh](Scripts/deps.sh). FFmpeg with libx265 and ffprobe are needed only to generate fixtures. No root access is used.

```sh
Scripts/deps.sh
Scripts/neural.sh
swift test -j 4
Scripts/package.sh
Scripts/install.sh
```

The first dependency build fetches pinned upstream sources and Python protobuf inside ignored `.deps`. To export the same objects from a local clone with initialized submodules, set `CHIAKI_SOURCE` to its absolute path. The app links its third-party dependencies statically. Its bundle includes native shader source and notices. Normal launch never imports another app's preferences. A separate, explicit compatibility path can adopt one matching local registration during owner-coordinated validation. See [TESTING.md](TESTING.md). Signing is local ad hoc. macOS can ask for permissions again after a rebuild. Quit the installed app before replacing it.

For a console-free session use `open -n ~/Applications/LumaDeck.app --args --offline`. [Testing](TESTING.md) covers the generated replay, correctness checks and test boundaries. See [architecture](ARCHITECTURE.md), [decisions](DECISIONS.md), [experiments](EXPERIMENTS.md), [performance history](BENCHMARKS.md) and [roadmap](ROADMAP.md).

The source is AGPL-3.0-only with the additional OpenSSL permission in [COPYING](COPYING). FSRCNNX shaders and weights © 2017–2021 igv, LGPL-3.0-or-later. See [third-party notices](THIRD_PARTY_NOTICES.md).
