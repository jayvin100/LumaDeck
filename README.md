# LumaDeck

A personal Apple Silicon PS5 Remote Play client for home play and away play over a private connection to your router. The 0.1 build pairs independently, decodes low-delay HEVC in VideoToolbox, scales luma in Metal, and outputs extended-range RGB to a native macOS window. The offline lab uses the same decoder and renderer as live play.

**Status** · Build 14 is installed. It adds PSN sign-in for away play, using the same sign-in flow as chiaki-ng. It also restores local startup retries and adds a router check that leaves the PS5 alone. The sign-in now passes PlayStation's checks and the PS5 answers. The direct connection between the Mac and the PS5 has not yet succeeded. The installed build enables the library's port guessing, which is untried. The away test waits for the owner's next trip. Real away play remains unverified. At home, a VPN route for the PS5's address sent the first Build 14 Connect into the tunnel. The installed build asks for the PS5 over the physical interface first and connected at home with that route present. Both builds keep one 16-channel renderer, local stream settings and automatic playback statistics. In the [first sustained Build 12 check](Docs/BENCHMARKS.md#build-12-live-baseline), the owner reported smooth motion, good sound and no password prompt. Longer sessions and repeat launches remain open. No gameplay or credentials are saved by the recorder.

Across two synthetic fullscreen visits with the app's regular settings, all 4,320 frames displayed and 88.5% arrived within 25 ms. [Paired rendering tests](Docs/BENCHMARKS.md#hq-and-native-render-cost) measured about half the offscreen render time of the original HQ + Advanced shader configuration. No measured claim yet for button-to-display latency, sustained power or perceived parity. See [the handoff](Docs/HANDOFF.md).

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

**PSN away play.** Choose **Session → Away from Home… → Sign In to PSN…**, or **Sign In** when LumaDeck can’t find your PS5 nearby. The first time, LumaDeck asks for the two Remote Play client values that chiaki-ng signs in with. Choose `gui/include/psnaccountid.h` from a chiaki-ng or PS5 Remote source checkout, or type them. LumaDeck saves them in Keychain on this Mac. Your browser then opens PlayStation sign-in. It ends on a blank page. Copy that page’s address, paste it into LumaDeck and choose **Set Up**. Pick your paired PS5 from the list. From then on, **Connect** tries your local network first and PSN when you’re away. **Forget PSN Sign-In…** removes the sign-in and the client values. A PS5 linked before the device identifier fix of 2026-12-14 needs one new sign-in. **Connect** asks for it.

The owner has signed in and linked a PS5. PlayStation refused the first away connection because that sign-in carried no [device identifier](Experiments/PSN/README.md#sign-in). A new sign-in passed that step. The Mac and the PS5 then failed to reach each other directly, and no away session has run yet. Do not share a password, sign-in address or token.

LumaDeck checks for your paired PS5 locally first. Normal playback uses LumaDeck’s own saved pairing. It never opens PS5 Remote or reads that app’s PSN sign-in. The PSN path needs no router information and keeps the same native video, audio and controller implementation.

In the development source, a build with independent PlayStation access can offer **Sign In to PSN** beside **Connect** after an unsuccessful local search away from home. The system browser would return directly to LumaDeck. **Link and Connect** confirms which PS5 to use and can wake it. Settings also offers **Link PS5** without connecting. These actions remain unavailable in the current packages.

#### Optional router connection

The optional WireGuard path requires a reachable server on the home router. The connection stays inside LumaDeck. The Mac's other apps keep their normal network.

A carrier-shared IPv4 address cannot receive direct internet connections. A DNS name alone cannot fix that. An alternative is a router with a global IPv6 address that accepts incoming WireGuard over IPv6. This still needs IPv6 on the travelling Mac. Support on the Archer AXE75 V1 is unconfirmed. See the [evidence and alternatives](Docs/DECISIONS.md#build-14--reachability-before-console-access).

1. Revoke any previously shared peer **on the router**. Removing the Mac's saved connection only deletes its Keychain item. Create a fresh, dedicated peer with home-network access and keep its file or QR image private. Leave the firewall on. No PS5 port forwarding or remote administration is required. See [TP-Link's server setup](https://www.tp-link.com/my/support/faq/3772/).
2. For the IPv6 test, check for a global WAN IPv6 address on the router and usable IPv6 on the Mac **off home Wi-Fi**. Use the Build 14 [standalone router check](Docs/TESTING.md#router-only-check) before a normal launch. A normal launch may wake the console. If Build 14 is already open and disconnected, choose **Session → Check Home Router…**.
3. Select the new export. If it contains the shared IPv4 address, enter the router's global IPv6 address without brackets or port in the optional field. You can also use a DNS name with an up-to-date AAAA record. The app keeps the original port and leaves the file unchanged. A changing address needs a reliable DNS updater for unattended use.
4. **Done** leaves the saved connection untouched. After authentication, **Save Connection** validates the paired destination and stores the connection separately in Keychain. The check proves only that the router answered from this network. Import only checks the file locally. In the newer source, choose **Away from Home → Home Router** to see that separate option.
5. When ready for a live session, choose **Connect** or reopen the app normally. Check **⌘I** for the selected path and requested bitrate. Home requests 80 Mb/s. A private route starts at 20 Mb/s or 12 Mb/s on an expensive, constrained or as-yet unconfirmed path. Actual payload varies. Mobile charges may apply.

**Live statistics** start automatically when connected. Check the **Video** menu for recording status and the number of sections saved. Each launch gets a local folder under `~/Library/Application Support/LumaDeck/PlaybackSessions`. Sections last about a minute. Disconnecting or quitting saves the final partial section. The reports contain aggregate performance data only. There is no gameplay, microphone, audio or controller recording. The app keeps these files until you remove them.

For a separate [one-minute check](Docs/TESTING.md#one-minute-check), choose **Video → Measure 60 Seconds of Playback** (⌘B). The last five manual live measurements stay separate from automatic sessions. Play uses a single native Metal renderer with the intact 16-channel FSRCNNX model. No preset choice is required or saved. It reuses unchanged neural luma regions and recomposes every frame with the current chroma and HDR data. The app bundle ships one model. Other implementations compile only in separate offline experiments. See the [council review](Docs/COUNCIL.md) and [performance record](Docs/BENCHMARKS.md). Matching a neural model alone does not establish visual parity with the old client.

## Build on the target Mac

Requires macOS 27.2 or newer on arm64, Xcode 27.2 including command line tools, Homebrew at `/opt/homebrew`, CMake, Ninja, pkg-config, Python 3 and the dependency versions in [Scripts/deps.sh](Scripts/deps.sh). FFmpeg with libx265 and ffprobe are needed only to generate fixtures. No root access is used.

```sh
Scripts/deps.sh
Scripts/neural.sh
swift test -j 4
Scripts/package.sh
Scripts/install.sh
```

The first dependency build fetches pinned upstream sources, Python protobuf and a checksum-verified arm64 Go toolchain and modules inside ignored `.deps`. To export the same objects from a local clone with initialized submodules, set `CHIAKI_SOURCE` to its absolute path. The app links its third-party dependencies statically. Its bundle includes native shader source and notices. Normal launch never imports another app's preferences. A separate, explicit compatibility path can adopt one matching local registration during owner-coordinated validation. See [TESTING.md](Docs/TESTING.md). Packaging signs the offline copy ad hoc. Quit the installed preview before upgrading. Installation selects a valid Apple Development identity for the matching personal team and checks the previous signed build's requirements. Run `Scripts/sign-local.py --dry-run` to check availability. When moving from the earlier ad hoc builds, macOS may ask once to let LumaDeck use its own saved registration. Review the app and item in the system prompt. Choose **Always Allow** only for that expected request if you want continuing access.

For a console-free session use `open -n ~/Applications/LumaDeck.app --args --offline`. [Testing](Docs/TESTING.md) covers the generated replay, correctness checks and test boundaries. See [architecture](Docs/ARCHITECTURE.md), [decisions](Docs/DECISIONS.md), [experiments](Docs/EXPERIMENTS.md), [performance history](Docs/BENCHMARKS.md) and [roadmap](Docs/ROADMAP.md).

The source is AGPL-3.0-only with the additional OpenSSL permission in [COPYING](COPYING). FSRCNNX shaders and weights © 2017–2021 igv, LGPL-3.0-or-later. See [third-party notices](THIRD_PARTY_NOTICES.md).
