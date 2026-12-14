# Decisions · 2026-12-13

## 1. Native Swift and a replaceable C boundary

Use AppKit for the window, lifecycle and Metal surface, SwiftUI for the lobby, Swift for orchestration, and C for the protocol ABI and real-time audio. SwiftPM builds the binary in Swift 5 language mode using the installed Swift 6.4.2 compiler. Sendable declarations over native resources rely on documented queue confinement. Strict Swift 6 language mode is follow-up work.

Two independent architecture assessments favored this design. No Rust compiler was found on PATH. A Rust static library would require another toolchain, callback boundary and shutdown protocol without moving the measured workload off the GPU. [chiaki-rust](https://github.com/murilex07/chiaki-rust) did not establish Apple Silicon live-play maturity. [Bakery](https://github.com/TheMuffinMann324/bakery_ps_stream) also wraps native code. Revisit Rust when it eliminates an evidenced subsystem problem. Objective-C++ remains viable for isolated tests.

## 2. Separate identity and minimal upstream footprint

Use the standalone LumaDeck repository, `app.lumadeck.local`, the user Applications directory and a new Keychain item. Link Device pairing is available. A later owner-authorized live test added an explicit compatibility path for an existing local registration. Normal launch uses only LumaDeck's Keychain item. Local Git archive export plus an isolated CMake tree preserves the original checkout and avoids its generated package data. Source pins, license texts and the cancellation and audio recovery changes in the build copy are recorded in [the notices](../THIRD_PARTY_NOTICES.md). Qt, FFmpeg decoding, libplacebo, Vulkan and MoltenVK are absent from this application. FFmpeg remains an offline fixture tool.

## 3. Control-plane correctness before optimization

The earlier PS5 Remote client's retry join is important. Match the lifetime guarantee with a distinct worker per attempt. The current upstream emits quit before the worker returns. A separate parameter-set header can arrive before the prior frame is flushed. Neither boundary can be inferred from GUI state. Use independent reducer, transport and decoding tests. Explicit connected Quit owns rest intent. A Mac wake requires deliberate reconnect to avoid turning on the console unattended.

## 4. One playback renderer

Build 3 exposed the two model sizes as player choices. The owner clarified that everyday play should have one profile. Build 4 ignores old quality preferences, has no quality menu and uses the full 16-channel model. The lighter model and dense 16-channel reference compile only in separate labs. The installation omits the lighter weights and the adaptive experiment is test-only. The checkerboard failure motivated mixed precision in the first and last kernels. Arrival-driven work and a newest-frame mailbox bound latency while preserving compressed picture dependencies. Compare display-link pacing using measured presentation deadlines before replacing this path.

Use runtime Metal source compilation because the optional command-line Metal component is absent. Prewarm shaders on the rendering worker before playing. Luma scaling is only one contributor to visual quality. Bilinear chroma and final resampling are the initial baseline. Evaluate alternate filters on matched moving material.

## 5. Keep experimental features isolated until they earn adoption

Whole-frame comparisons, Core ML inference, Winograd convolutions and MetalFX have standalone implementations. The production candidate compares only inputs to the luma model and still composites every image. Its dependency radius and exactness checks are documented in [the neural lab](../Experiments/Neural/README.md). Queueing costs and color integrity must be compared in a full pipeline. No adaptive decision can treat a thermal pressure category as a temperature or a device preference as proof of execution. See [experiments](EXPERIMENTS.md).

## 6. Recover from packet bursts before changing clocks

Build 5 could trim a newly arrived batch immediately before an output pull, then starve on the next producer gap. [Offline tests](BENCHMARKS.md#build-6--audio-recovery-and-presentation-checks) reproduced this cycle. Build 6 judges excess backlog after accounting for the current pull. A short pull begins a bounded refill interval, and subsequent bursts have one packet of extra headroom. The nominal start threshold is unchanged. Queue peaks and silence during initial recovery can increase. Listen for this trade-off during the next live test. Keep the slow clock correction experiment isolated.

The owner also saw uneven video. Separate compressed arrival, decoded callback, wait-related replacement and drawable timing before changing presentation policy. The renderer still uses the same network and immediate submission. The three cheaper reconstructions had higher overall error against the independent synthetic original.

## 7. Recover sound within the current packet and measure remaining gaps

Build 6 could hand Opus an empty unit while the same packet contained a usable copy. [The pinned receiver change](../Scripts/audio-recovery.patch) visits earlier copies in sequence and defers concealment when the missing unit could still be ahead in that packet. It adds no wait for a later packet. Keep haptics in their original order. The output callback smooths interruptions in place without increasing prefill. Count concealment, absent decoder output and output clock jumps separately. Check for overlapping video and audio gaps before attributing a problem to one stage.

The owner ran several consecutive trials. Keep the latest five live reports together under one atomic replacement, with a separate file for replays. Preserve existing top-level fields for the newest result. The test report retains aggregate counts only.

In immediate playback, defer neural encoding until the renderer has accepted a drawable. Encoding a superseded frame could invalidate a good reference and cost a full redraw. Keep split submission and minimum-duration presentation in the lab until both latency and delivery qualify.

## 8. Use matched pictures to diagnose uneven motion

Delivery was high across later build 7 trials, yet frame spacing and latency still varied. A marginal count of input gaps and another of display gaps cannot tell whether both describe the same pictures. Build 8 uses source order to compare adjacent intervals. It also joins asynchronous GPU and screen callbacks in a bounded table only during an explicit measurement. Positive wait intervals enter fixed-size histograms. Check the number of timing samples before interpreting the result. Keep the scheduled target, refresh preference, reduced drawable depth and split GPU submissions in the offline lab. [The initial comparisons](BENCHMARKS.md#build-8--frame-spacing) did not establish consistent improvement at matched latency and delivery.

## 9. Make statistics continuous and keep installation identity stable

The owner wants an entire play session available for analysis without stopping to start each measurement. Keep a per-launch directory and one aggregate per roughly 60 seconds. Use a serial writer, fixed-size timing summaries and a short callback drain. A separate optional manual measurement keeps its previous behavior. Preserve partial sections on exit and mark incomplete accounting. The archive grows with time played. It stores no pictures, sound, device addresses, account information or controller events.

Earlier ad hoc signatures changed with the executable. The owner reported repeated password prompts when opening updated builds. The exact dialog was not identified. Keep the registration in Keychain. Install using a valid personal Apple Development identity. Verify the app identifier and signing team, and require the new and previous signed builds to satisfy each other's designated requirements. Select only a unique matching personal team and stop the installation if it cannot be established. The first migration from an ad hoc build can still require owner authorization. Keep all identity metadata local. See [Apple's signing guidance](https://developer.apple.com/library/archive/technotes/tn2206/_index.html) and [Keychain access choices](https://support.apple.com/en-gb/guide/mac-help/kychn002/26/mac/26).

## Build 11 · shared receive path and renderer

Use one receive-buffer request local to the UDP socket. Leave the advertised protocol window, requested bitrate and congestion cap alone. The [linked counter](../Scripts/transport-feedback.patch) applies a 16-bit source clock and counts distinct datagram starts under the report lock. Do not infer missing datagrams when widths or spacing disagree. This leaves some loss uncertain during grouping changes. Re-evaluate the estimate on actual traffic before changing source quality.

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

## Build 14 · reachability before console access

**After the Council.** The owner uses PS5 Remote, a separate macOS app built with chiaki-ng. Local build evidence supersedes the initial assumption that this was Sony's app. Prioritize PS5 Remote's PSN connection design and keep the LumaDeck player. The [source comparison and offline test](../Experiments/PSN/README.md) identify the boundary at libchiaki's session callbacks. The Qt GUI handles login and renewal with a third-party application secret. Do not port that credential, read another application's saved login or treat a public-client login flow as supported without evidence. Keep the following router work as a fallback.

Use an authenticated WireGuard response as the first external router test. The exported IPv4 address is in [carrier-shared space](https://www.rfc-editor.org/rfc/rfc6598.html). DNS and keepalives cannot create a publicly reachable address there. The existing home network has no confirmed general-purpose gateway beyond the consumer router. Keep the current service and equipment.

- **First test, IPv6.** An [older TP-Link staff response](https://community.tp-link.com/en/home/forum/topic/663898) describes IPv4-only VPN servers. The [US AXE75 V1 notes](https://www.tp-link.com/us/support/download/archer-axe75/v1/) for 1.5.6 Build 20260623 mention security and stability. They make no IPv6 VPN commitment and cannot certify another region. TP-Link explicitly describes IPv6 WireGuard on a [different model](https://community.tp-link.com/en/home/forum/topic/857584). Neither blanket support nor blanket failure is established. Test the actual router with a new peer from a separate IPv6-capable network. IPv6 inside the tunnel, a global IPv6 address, a successful local connection or a DNS record alone cannot prove the server listens over IPv6.
- **IPv4-only roaming.** If inbound IPv6 works, an authorized dual-stack UDP relay could carry encrypted WireGuard packets from IPv4 to IPv6 without home hardware. It would need a stable home endpoint, access controls, bandwidth and a measured latency budget. No suitable free relay is established. A public relay cannot reach a home with no inbound path or cooperating outbound node. [TP-Link's VPN FAQ, Q6](https://www.tp-link.com/my/support/faq/3799/) rules out assuming server-initiated LAN access through the consumer VPN client.
- **PSN.** The pinned library includes the traversal implementation. Its [public header](https://github.com/chiaki-ng/chiaki-ng/blob/f30da0aaeb96fc0026cc03683153f682352e7d7c/lib/include/chiaki/remote/holepunch.h#L175-L194) requires a device-bound PSN authorization with specific scopes. Local console registration does not grant this access. PlayStation issues no registration for outside Remote Play clients. chiaki-ng signs in with the Remote Play client values published in its source. The owner withdrew the earlier restriction on using them. See [PSN sign-in](#psn-sign-in--2026-12-14). Even with authorization, [upstream](https://chiaki-ng.github.io/chiaki-ng/setup/remoteconnection/) documents UDP traversal failures on some networks.
- **Home gateway.** [Embedded tsnet](https://tailscale.com/docs/features/tsnet) handles the travelling endpoint. An ordinary console still needs a [subnet router](https://tailscale.com/docs/features/subnet-routers) on the LAN. [LG's service lifecycle](https://webostv.developer.lge.com/develop/guides/js-service-basics) gives no guarantee of continuous execution on a stock TV. No supported unattended gateway on the available devices was established.

Keep router authentication and console identity as separate checks. A valid response enables a deliberate save. It does not authorize a wake in the checker. Leave quality, rendering, presentation policy and the direct stream request intact. The [payload experiment](BENCHMARKS.md#synthetic-main10-payloads) shows why the average bitrate alone is insufficient for tuning the away request.

## Build 15 · direct display · 2026-12-14

Fullscreen HDR playback through Build 14 was composited. The [cause](BENCHMARKS.md#why-fullscreen-was-composited) was the system HDR10 tone mapper that `CAEDRMetadata` requests, not the window hierarchy or the pixel format.

- **Roll highlights off in the video shader.** Set no EDR metadata. `Video.metal` applies the BT.2390 curve on the largest channel, in PQ code space, to fit the display's current headroom. All three channels scale by one factor, so hue is kept. Below the knee the picture is exact. It is off when the headroom reaches the stream's peak, and until the headroom is known. The layer then goes straight to the display with sync still on. Arrival to display fell by about 2.6 ms in the lab and the 25 ms deadline was met more often.
- **Peak.** Use the stream's content light level, then its mastering display, then 1000 cd/m². The PS5 stream declared neither on 2026-12-14. Clamp anything above the peak to the display peak while the roll-off is on.
- **Headroom.** Read on the main thread at screen changes and once a second, because a brightness ramp does not always post a notification.
- **A visible difference, accepted on principle and pending the owner's eyes.** When the display cannot reach the peak, the system mapper darkened the whole picture and lifted near-black. The own curve keeps diffuse white where the stream put it and compresses only highlights. At the headroom seen during play the two agree. The system mapper stays in the lab as the named reference, `LUMADECK_LAB_OUTPUT=system`.
- **Keep display sync.** Presenting without it measured better and [tore visibly](BENCHMARKS.md#presentation-without-display-sync-rejected). Presentation timestamps cannot show a tear, so a change to how frames reach the screen needs the owner's eyes as well as numbers.
- **No Game Mode.** The keys turned it on and the renderer's [GPU time doubled](BENCHMARKS.md#live-checks) during heavy scenes. The likely cause is [macOS lowering the GPU clock under Game Mode on this chip](BENCHMARKS.md#link-stalls), reported by others and not confirmed here. Do not add them back without a live run of at least six minutes on heavy content. A wired controller is the available way to shorten input polling.
- **Hide the pointer** when video shows and after entering full screen. It returns when the mouse moves.
- **Request 80,000 kbit/s at home.** The console honours it and paces each frame out at 90 to 118 Mbit/s instead of 38 to 40. On a [matched calm scene](BENCHMARKS.md#home-request-of-80000-against-40000-kbits) a frame completed 1.8 ms sooner (0.85 against 2.66 ms), arrival intervals were tighter (p99 21.6 against 24.8 ms) and the time from arrival to the screen was unchanged, with no loss. Larger frames gain in proportion. The encoded video rate did not rise, so the picture is not sharper. The gain is a few milliseconds, not the larger differences of the first unmatched pair. Away routes keep 20,000 and 12,000. Reconsider if a home link shows loss or if the two unexplained bursts of late pictures at 80,000 recur.
- **Record the stream's peak** per two-second slice, with a count of slices where it was assumed.

## Build 16 · pointer and stream request · 2026-12-15

- **Hide the pointer again 1.5 s after it rests over the video.** One trackpad touch used to leave it visible, and the session after such a touch ran on the slow display path. With the change a [live run with two touches](BENCHMARKS.md#pointer-change-and-picture-types--0016-to-0020) stayed fast. The menu bar stays reachable.
- **Keep the request at 80,000 kbit/s and 60 pictures a second.** The console's unrequested keyframes [persist at 40,000 and at 30 pictures a second](BENCHMARKS.md#keyframes-against-requested-bitrate-and-frame-rate--0052-to-0059); 30 doubles each hitch and 40,000 never shortens one.
- **No minimum hold for small pictures.** The [lab](BENCHMARKS.md#spacing-lab--hold-small-against-immediate--0035) showed the system does not honour a 12.5 ms hold on this display.

## Home console behind a system VPN route · 2026-12-14

At home, Connect went to PSN and failed. A system VPN held a host route for the console's home address, advertised by a peer that was offline. The system sent the local search into the tunnel and nothing answered. One status query bound to Wi-Fi reached the console. The same query on the system route did not.

- **Ask the physical interface first.** When the system route for the saved address is not direct and a physical interface's subnet holds that address, LumaDeck probes that interface first. Only a reply from the paired console selects it. Discovery, wake, the session request, control and stream sockets are then bound to it.
- **Keep the system route as the fallback.** A miss or another console's reply falls back to the route the system chose. A working VPN path therefore still serves a network away from home that reuses the home address range.
- **Leave the ordinary home path alone.** With a direct system route there is no extra probe and no binding.
- **Limits.** Pairing is not bound, so Link Device behind such a route still fails. The owner has one Mac and one console and does not plan to pair again, so this is left. PSN's local candidates follow system routes. The owner's VPN settings are theirs to change.

## PSN sign-in · 2026-12-14

**Owner decision.** Sign in the way chiaki-ng and PS5 Remote do. The owner withdrew the earlier instruction against reusing those client values and asked for every rule derived from it to be removed. An "own registration" for LumaDeck was never obtainable. Follow the reference flow: the default browser, PlayStation's Remote Play redirect page, a pasted address, client authentication on the code exchange, renewal and account lookup. The owner enters the two client values once in the app. LumaDeck keeps them in a separate Keychain item. They never enter Git, a package, a preference, a log or a diagnostic. This uses the same client identity as chiaki-ng on the owner's account. PlayStation has not approved LumaDeck.

**Device identifier.** The sign-in address ends with a new client device identifier, as the reference client's does. A saved link records that its sign-in carried one. A link without the mark asks for a new sign-in instead of failing at PlayStation.

**Refused PSN setup.** Automatic retries are wake-free and never use PSN. A PSN setup that fails before the console request therefore ends the attempt with its reason on screen, and the next **Connect** tries PSN again. During other retries the first reason stays on screen.

**Console-free check.** `--check-psn` tests the stored sign-in against PlayStation only. It opens the notification channel and an empty PSN session, prepares the local offer a connection would post, then removes everything. It names no console and sends no console request, so it needs no console coordination. It does use the owner's sign-in.

**Port guessing.** Many travelling networks give each destination a different outside port, so the port a lookup reports is not the one the PS5 must reach. LumaDeck always enables the pinned library's own remedy, `chiaki_holepunch_session_force_port_guessing`, with the library's defaults of 75 offered ports and 250 probing sockets. The library applies it only when the router rewrites the port. chiaki-ng leaves it as a manual setting. A manual switch would break "press Connect anywhere", and a failed attempt cannot retry with it because the console request may already have woken the PS5. The probing sockets need more than a launched app's 256 descriptors. LumaDeck raises its own soft limit to 1,024 and no further, because libchiaki still uses `select`. See the [measurements](BENCHMARKS.md#psn-sign-in-with-the-chiaki-ng-flow).

**Private setup log.** A PSN connection now keeps the library's progress lines as well as its errors and warnings, because a failed traversal logs one error and no cause. They can hold network addresses. The file stays owner-only, is replaced on each failure, and is never displayed, attached or committed. Verbose levels stay off because they print message bodies.

**One lobby action.** The lobby shows **Connect**, and **Sign In to PSN…** only when it applies. **Away from Home…** stays in the Session menu.

The paragraphs below record the earlier design. The rule that sign-in stay hidden until LumaDeck had its own registration no longer applies. The account, console binding, local-first and wake rules still apply.

### Earlier conditional design

Build the native sign-in, renewal and [connection path](../Experiments/PSN/README.md) independently of live service access. The owner's successful PS5 Remote session is strong evidence for pursuing the shared transport. Router configuration plays no part in PSN sign-in. The source includes a system browser callback and a candidate public-client exchange with PKCE. [OAuth ties a code to its client and redirect](https://www.rfc-editor.org/rfc/rfc6749.html#section-4.1.2). A general [native OAuth flow](https://www.rfc-editor.org/rfc/rfc8252.html) is insufficient evidence that PlayStation offers this contract for Remote Play. [PlayStation's authorized apps page](https://www.playstation.com/en-us/support/account/manage-authorized-apps/) describes user consent and unlinking. It does not issue an application registration.

Ship no client values, generic callback receiver, login import or dependency on another player's session. Store any grant in its own non-synchronizing Keychain item. Bind it to the selected account, console and existing pairing. Recheck locally just before a wake-capable request. End the attempt on any later failure. A verified wrong console disables just that selection. A transient failure leaves the selection intact. Keep the installed client, pairing and the working PS5 Remote installation untouched.

**Standalone playback.** The owner intends to retire PS5 Remote. Keep the browser return, sign-in record, local route, PSN control and native player inside LumaDeck. Opening another player does not meet this goal. The separate [PS5 Remote Setup flow](../Experiments/PSN/README.md#connection-sequence) demonstrates that account sign-in and PSN traversal work in that client. LumaDeck now follows the same sign-in flow.

Use a passive sign-in invitation on an eligible off-link miss after the local search and optional router fallback. Keep settings linking free of console requests. Let a user who selects **Link and Connect** explicitly authorize one fresh local-first attempt. Preserve the full local search on a possible home LAN, and retain wake-disabled recovery during a temporary service outage before a console request. Stop without another request once a wake may have been sent.
