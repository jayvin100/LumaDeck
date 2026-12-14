# LumaDeck

A native PS5 Remote Play client for Apple Silicon Macs.

LumaDeck uses [libchiaki](https://github.com/chiaki-ng/chiaki-ng) for the Remote Play protocol and replaces the rest of the player with a native macOS pipeline. It decodes HEVC in hardware with VideoToolbox, upscales and outputs HDR in Metal, plays audio through Core Audio and reads controllers through the GameController framework.

> **Unofficial.** LumaDeck is an independent project. It is not affiliated with, endorsed by or sponsored by Sony Interactive Entertainment. PlayStation, PS5 and Remote Play are trademarks of Sony Interactive Entertainment Inc.

## Highlights

- **Native HDR video.** An asynchronous hardware VideoToolbox session decodes low-delay 10-bit HEVC into IOSurfaces. HDR10 metadata is kept for each picture, and frames are presented as extended-range RGB in a native window.
- **Neural upscaling on the GPU.** One Metal pass runs a 16-channel FSRCNNX model on luma. It reuses unchanged 16×8 tiles between frames and recombines chroma and HDR data on every frame.
- **Real-time discipline.** The audio render callback is allocation-free and lock-free, fed by a single-producer, single-consumer ring. Video keeps one GPU frame in flight, and the newest frame wins. Frame delivery is measured with the display's actual present times, not command completion.
- **Away from home.** PSN sign-in follows chiaki-ng's flow. An optional WireGuard tunnel to a home router runs inside the app. It uses wireguard-go and gVisor, built as a Go static library, so no system VPN is installed.
- **Measured.** Playback statistics are recorded every minute. An offline replay lab uses the same decoder and renderer as live play, and every build's results are kept in [the benchmark history](Docs/BENCHMARKS.md).

## Status

LumaDeck is a young project (first commit December 2026) and is changing quickly.

| Area | State |
| --- | --- |
| Home network play | Works: pairing, wake, HDR video, audio and controller input |
| Away play over PSN | Sign-in and the console request work. The direct Mac-to-PS5 connection has not succeeded yet |
| Away play over WireGuard | Passes encrypted loopback tests. Not yet tried away from home |
| Not yet measured | Button-to-display latency, sustained power, multi-hour stability |

Current progress is tracked in [the handoff](Docs/HANDOFF.md) and [roadmap](Docs/ROADMAP.md).

## Requirements

- Apple Silicon Mac with macOS 27.2 or newer
- Xcode 27.2 with command line tools
- Homebrew at `/opt/homebrew` with CMake, Ninja, pkg-config and Python 3. [Scripts/deps.sh](Scripts/deps.sh) lists the pinned versions of everything else
- A PS5 with Remote Play enabled

## Build

```sh
Scripts/deps.sh      # fetch and build pinned dependencies into .deps
Scripts/neural.sh    # generate the upscaling model resources
swift test -j 4
Scripts/package.sh   # build .build/LumaDeck.app
Scripts/install.sh   # install to ~/Applications
```

Nothing is installed system-wide and no root access is needed. To try the player without a console, run `open -n ~/Applications/LumaDeck.app --args --offline`.

[The guide](Docs/GUIDE.md) covers pairing, shortcuts, away-from-home setup and signing. [Testing](Docs/TESTING.md) covers the replay fixtures and full check suite.

## Project layout

| Path | Contents |
| --- | --- |
| [Sources/LumaDeck](Sources/LumaDeck) | Swift app: session lifecycle, video, rendering, audio, controller and PSN |
| [Sources/CTransport](Sources/CTransport), [Sources/CAudio](Sources/CAudio) | C bridge to libchiaki, and the audio ring |
| [Away](Away) | Go WireGuard transport, linked as a static library |
| [Experiments](Experiments) | Offline lab: reference renderers, presentation timing, audio and PSN checks |
| [Scripts](Scripts) | Dependency, build, packaging and test scripts |
| [Tests](Tests) | XCTest suite |
| [Docs](Docs) | [Architecture](Docs/ARCHITECTURE.md), [decisions](Docs/DECISIONS.md), [experiments](Docs/EXPERIMENTS.md), [testing](Docs/TESTING.md), [benchmarks](Docs/BENCHMARKS.md) and [design reviews](Docs/COUNCIL.md) |

## Development

LumaDeck is built with AI coding agents working under the rules in [AGENTS.md](AGENTS.md). Independent multi-model design reviews are recorded in [Docs/COUNCIL.md](Docs/COUNCIL.md), and live hardware results in [Docs/BENCHMARKS.md](Docs/BENCHMARKS.md).

## License

LumaDeck is licensed under AGPL-3.0-only, with an additional permission for OpenSSL. See [COPYING](COPYING). FSRCNNX shaders and weights are © 2017–2021 igv, LGPL-3.0-or-later. All third-party components are listed in [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
