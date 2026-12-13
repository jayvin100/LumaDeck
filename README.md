# LumaDeck

A personal Apple Silicon PS5 Remote Play client for a local network. The 0.1 build pairs independently, decodes low-delay HEVC in VideoToolbox, scales luma in Metal, and outputs extended-range RGB to a native macOS window. The offline lab uses the same decoder and renderer as live play.

**Status** · Offline integration build. See [HANDOFF.md](HANDOFF.md) for verified results and open work. Production performance, visual parity and thermal targets require separate qualification.

## Play

Open `~/Applications/LumaDeck.app`. On first launch choose **Pair PS5**. Enter the console's private IPv4 address, the Base64 representation of the eight-byte PSN account ID, and the eight-digit Link Device code shown in PS5 Settings → System → Remote Play. Allow Local Network access. The linking code and account ID stay out of saved settings. The app stores its registration locally in Keychain. A changed DHCP address requires pairing again in this build.

On subsequent launches LumaDeck checks the saved address and console identity. It requests wake on standby, connects, and enters fullscreen after receiving video. Use the Session menu for explicit control.

| Action | Shortcut |
| --- | --- |
| Connect | ⌘K |
| Disconnect and leave console on | ⇧⌘D |
| Quit and request rest if still connected | ⌘Q |
| Toggle diagnostics | ⌘I |
| Open a raw offline replay | ⌘O |

Only the app's explicit Quit action requests rest. Use **Disconnect and Leave Console On** before quitting if the console should stay awake. System termination, sleep, window close and link loss leave it on. Reconnect manually after Mac sleep.

**Video** offers Direct, Spatial (default), Advanced and experimental Adaptive. Advanced uses the intact 16-channel FSRCNNX model. Matching the model alone does not establish parity with the complete libplacebo pipeline.

## Build on the target Mac

Requires macOS 27.2 or newer on arm64, Xcode 27.2 including command line tools, Homebrew at `/opt/homebrew`, CMake, Ninja, pkg-config, Python 3 and the dependency versions in [Scripts/deps.sh](Scripts/deps.sh). FFmpeg with libx265 and ffprobe are needed only to generate fixtures. No root access is used.

```sh
Scripts/deps.sh
Scripts/neural.sh
swift test -j 4
Scripts/package.sh
Scripts/install.sh
```

The first dependency build fetches pinned upstream sources and Python protobuf inside ignored `.deps`. To export the same objects from a local clone with initialized submodules, set `CHIAKI_SOURCE` to its absolute path. The app links its third-party dependencies statically. Its bundle includes native shader source and notices. Signing is local ad hoc. macOS can ask for permissions again after a rebuild. Quit the installed app before replacing it.

For a console-free session use `open -n ~/Applications/LumaDeck.app --args --offline`. [Testing](TESTING.md) covers the generated replay, correctness checks and test boundaries. See [architecture](ARCHITECTURE.md), [decisions](DECISIONS.md), [experiments](EXPERIMENTS.md), [performance history](BENCHMARKS.md) and [roadmap](ROADMAP.md).

The source is AGPL-3.0-only with the additional OpenSSL permission in [COPYING](COPYING). FSRCNNX shaders and weights © 2017–2021 igv, LGPL-3.0-or-later. See [third-party notices](THIRD_PARTY_NOTICES.md).
