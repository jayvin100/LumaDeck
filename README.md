# LumaDeck

A personal Apple Silicon PS5 Remote Play client for home play and away play over a private connection to your router. The 0.1 build pairs independently, decodes low-delay HEVC in VideoToolbox, scales luma in Metal, and outputs extended-range RGB to a native macOS window. The offline lab uses the same decoder and renderer as live play.

**Status** · Build 13 adds automatic home and away selection. It keeps the single 16-channel renderer, local stream settings and automatic playback statistics. Encrypted offline tests pass. An away session on a real PS5 remains unverified. In the [first sustained Build 12 check](BENCHMARKS.md#build-12-live-baseline), the owner reported smooth motion, good sound and no password prompt. Longer sessions and repeat launches remain open. No gameplay or credentials are saved by the recorder.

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

### Away from Home

LumaDeck uses the paired PS5 directly whenever it answers. On a different network, it can reach that same console through a WireGuard server on your home router. The connection stays inside LumaDeck. The Mac's other apps keep their normal network. This build has no PSN sign-in or cloud relay.

1. Check that your router has a reachable internet address. A shared carrier address (CGNAT) prevents direct inbound access. Ask your provider about dynamic public IPv4 if needed. A dynamic DNS name helps with changes of public address. It cannot remove CGNAT.
2. Enable the router's WireGuard **server** with home-network access and make a dedicated peer. Export the configuration file or QR image to the Mac privately. Keep the router firewall enabled. No PS5 port forwarding or remote administration is required. See [TP-Link's setup guide](https://www.tp-link.com/sg/support/faq/3772/).
3. While disconnected, choose **Session → Away from Home → Import**. Choose a WireGuard configuration file or a single QR image. Import validates the data locally, saves it to a separate Keychain item and leaves the console alone. Use **Connect** or reopen LumaDeck to play. Use **Remove Connection** to remove the saved item. Revoke that peer separately on the router if a copy of its export was shared.
4. Check **⌘I** for the selected path and requested bitrate. The regular home request is 40 Mb/s. The away request starts at 20 Mb/s or 12 Mb/s on a connection macOS reports as expensive or constrained. Actual payload varies. Mobile charges may apply.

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

The first dependency build fetches pinned upstream sources, Python protobuf and a checksum-verified arm64 Go toolchain and modules inside ignored `.deps`. To export the same objects from a local clone with initialized submodules, set `CHIAKI_SOURCE` to its absolute path. The app links its third-party dependencies statically. Its bundle includes native shader source and notices. Normal launch never imports another app's preferences. A separate, explicit compatibility path can adopt one matching local registration during owner-coordinated validation. See [TESTING.md](TESTING.md). Packaging signs the offline copy ad hoc. Quit the installed preview before upgrading. Installation selects a valid Apple Development identity for the matching personal team and checks the previous signed build's requirements. Run `Scripts/sign-local.py --dry-run` to check availability. When moving from the earlier ad hoc builds, macOS may ask once to let LumaDeck use its own saved registration. Review the app and item in the system prompt. Choose **Always Allow** only for that expected request if you want continuing access.

For a console-free session use `open -n ~/Applications/LumaDeck.app --args --offline`. [Testing](TESTING.md) covers the generated replay, correctness checks and test boundaries. See [architecture](ARCHITECTURE.md), [decisions](DECISIONS.md), [experiments](EXPERIMENTS.md), [performance history](BENCHMARKS.md) and [roadmap](ROADMAP.md).

The source is AGPL-3.0-only with the additional OpenSSL permission in [COPYING](COPYING). FSRCNNX shaders and weights © 2017–2021 igv, LGPL-3.0-or-later. See [third-party notices](THIRD_PARTY_NOTICES.md).
