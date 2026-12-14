# Testing

`Scripts/check.sh` is offline and uses synthetic content. Do not run the GUI tests over a game or during a controlled benchmark. They briefly show the application and can take focus.

## Reproduce

```sh
Scripts/check.sh
```

This builds isolated dependencies, generates shaders, runs XCTest, verifies the Metal and Core ML models against a scalar implementation, exercises GPU equality and MetalFX, creates a deterministic stream, exercises each offline control, then packages the single playback renderer and replays it. Check the first error if any step fails.

Individual checks from the repository root after dependency preparation:

```sh
Scripts/neural.sh
swift test -j 4
Scripts/neural.sh verify
Experiments/Apple/run.sh verify
Experiments/Reuse/run.sh
Scripts/fixture.sh
Experiments/Pipeline/run.sh exact Playback
Experiments/Presentation/run.sh build
Scripts/package.sh
.build/LumaDeck.app/Contents/MacOS/LumaDeck --smoke .build/fixture.hevc Playback
codesign --verify --deep --strict .build/LumaDeck.app
otool -L .build/LumaDeck.app/Contents/MacOS/LumaDeck
```

Unknown or conflicting launch arguments fail closed. Only a normal launch with no arguments automatically loads a pairing and tries to connect. The release smoke launch bypasses registration, no matter which console is saved. It expects every access unit to decode, no failures or rejections, at least one displayed frame, and settled counts. Each decoded frame in a completed replay should be submitted or replaced. During a live disconnect, a pending frame can instead be counted as cancelled. Submitted work should equal completed work and presented plus skipped frames. It waits for presentation callbacks up to a bounded drain. A functional pass can still have drops or uneven pacing. Measure those separately.

The generated fixture is 120 frames of Annex B HEVC Main10, 1920×1080 at 60 Hz, video-range BT.2020 non-constant-luminance with PQ, left chroma and HDR10 metadata. It includes steps, ramps, saturated bars, thin moving geometry, source pairs and stills. The encoder uses no B frames, AUD delimiters and repeated headers. The SHA-256 observed with FFmpeg 9.1 and x265 4.3 was `945f99f55ca79dca418dfece29e2a3f768aa862a2f95416e56eafd6834f9b535`. Retain the same bitstream across candidates. An intentional repeat at the encoder input need not be bit-identical after decode.

The named control renderers compile only in the standalone lab. The app rejects them even in smoke mode. Playback is the app path. Use `python3 Scripts/fixture.py .build/motion.hevc --motion` for a full-field scrolling stress test, then `.build/offscreen/measure Playback .build/motion.hevc exact` after building the offscreen runner. Exact verification reads back both 3840×2160 luma surfaces and compares every bit on every decoded frame. It is excluded from timing. Use `Experiments/Dense/run.sh accuracy` for alternative mapping kernels and `Experiments/Pipeline/run.sh appearance MetalFX` for the final RGB comparison. Compare [the measured trials](BENCHMARKS.md) separately.

## Checkpoints

- Run `Experiments/Audio/receiver.sh` after `Scripts/deps.sh` to check synthetic redundant audio, true gaps, duplicates, sequence wrap and haptics ordering through the linked receiver. The second executable compares the linked estimator with a [fixed-width offline counter](BENCHMARKS.md#audio-sequence-accounting). It asserts the linked results, boundary behavior, changes of width, concurrent resets and socket fallback. No packets are sent.
- Run `Experiments/Audio/check.sh` for 27 virtual minute-long tests of jitter and packet grouping with the production C ring. No audio device is opened. See [challenger checks](../Experiments/Challengers/README.md) for optional training, accuracy and timing trials.
- Use `Experiments/Audio/clock.sh` for virtual clock drift and heavy jitter. The optional clock correction lives in that experiment only.
- Run the [cooperative mapping checks](../Experiments/Cooperative/README.md) and [final color comparisons](../Experiments/Composition/README.md) separately from timed trials.
- The integrated XCTest suite covers session effect ordering, stale IDs, cancellation, wake without reconnection, quit/disconnect races, startup visibility, silent-loss thresholds, metrics reset and histogram math, adaptive decisions, private-host validation, identity matching, ring-buffer behavior, gamepad mapping, trigger parsing, Annex B assembly, replay boundaries, P010 plane mapping, GPU color reference patches and neural dispatch.
- Separate tests of the model cover textures, a ramp, impulses, a checkerboard and a constant input. GPU reuse tests mutate individual luma and chroma values and invalidate context keys. These tests do not validate real motion quality.
- [The separate display trial](../Experiments/Presentation/README.md) requires a free built-in display. Run `Experiments/Presentation/run.sh verify Playback arrival` and repeat with `Playback link` and `Advanced arrival`. It opens a passive screen-sized window and checks frame accounting without reporting timing.
- The offscreen pipeline runs production decoding and rendering with a private target. A real window is required for drawable timing. Neither establishes end-to-end input latency.
- For a real account, only the owner should type the linking code, login PIN or account information into the local app. Never include any of these values in a test log.

## Coordinated live acceptance

Wait for the owner to confirm a free console for each live test. Keep the fallback closed while connected. Never run these checks as part of an automated build. On a fresh Mac use Pair PS5. If the app already offers Connect, use the saved pairing. Resolve any Local Network prompt locally. A command-line launch and a Finder launch may have different access. Always verify the ordinary launch separately.

### Automatic live sessions

Starting with build 9, the app opens a new section when a normal connection becomes active. There is no countdown over the game. Check **Video** for status. Each file under `~/Library/Application Support/LumaDeck/PlaybackSessions/<launch>/` holds a single live aggregate. Read files in numeric order. Summaries have actual durations. Use sample counts for weighting and avoid averaging percentile values to obtain a combined percentile. The app keeps full launch histories separately from the five manual reports.

Each session pauses during a restricted screen, disconnect or retry. A fresh connection resumes collection. Clean quit waits for queued writes. A crash, forced quit or storage failure can lose unsaved data. Check the menu for write failures and inspect `settled` before interpreting every section. In particular a partial final section can still have outstanding callbacks. Replay and validation never activate automatic logging.

For one Build 11 through 15 launch, run `python3 -B Experiments/Playback/summary.py "$folder"` locally with the path to one launch directory. It checks the numeric sequence, includes unsettled sections and short tails, pools frame counts and interval moments and weights bitrate by counter time. It rejects other builds, replay reports and gaps in the file sequence. Compare `postGPUSamples` with `presented` before interpreting latency. Check the individual sections for drift, startup events and reconnects. A complete file sequence cannot detect a missing final write. Run `python3 -B Experiments/Playback/test_summary.py` for synthetic checks.

Build 12 adds an array of 30 two-second windows and one rollover tail. Source arrival chooses the window, even for late callbacks. Each window records aggregate timing, cadence and once-per-second samples of LumaDeck's own window state, overlay, badge, HDR request, display headroom and Low Power Mode. A short event between samples may be invisible. The reader compares windows with at least 90 matched frames and intervals and 95% pairing coverage. High delay means at least 18 ms after GPU completion and 95% of intervals near multiples of 8.33 ms. Low delay means at most 14 ms. These are exploratory signatures. Neither proves direct scanout or actual refresh rate. The reader excludes the overflow tail only from this classification. Keep the first fullscreen baseline free of manual badges and diagnostics.

Receiver measurements start at local parsed video packet admission. Each matched picture records its maximum queue residence through the start of a flush, included in time to the assembled callback. A long delivery gap can coincide with both a first-packet gap and a queue hold of at least 4 ms. The categories overlap. Only the latest available quality fields since the preceding delivery are sampled. Counts distinguish omitted fields from zero. Leave reported units uninterpreted until independently established. Timing slots can collide and omit samples. Successful FEC repair is separate from reference substitution. Clock estimates fit mean depth across uninterrupted full sections with no recorded audio discontinuity. A weak fit cannot justify changing the resampling policy.

Use `LUMADECK_LONG_RECORDING_TEST=1 swift test -j 4 --filter PlaybackRecorderTests` to simulate six hours at 60 fps, including an independent manual window and a final partial section. It feeds synthetic events to the recorder with a virtual clock and temporary storage. This is a functional check. It does not exercise live media or sustained operating conditions.

### One-minute check

With video visible on the **Mac**, choose **Video → Measure 60 Seconds of Playback** (⌘B). Look at the bottom center of the Mac window or reopen the Video menu to read progress. Only the owner controls the game. Wait for **Saved**. A restriction or a disconnect cancels the run and preserves the previous file. Confirm freshness before interpreting the local report. The app atomically replaces `~/Library/Application Support/LumaDeck/LastTrial.json` for live play and `LastReplay.json` for a sufficiently long manual replay. Starting in build 7, the app retains up to four older live aggregates in `previousTrials`, newest first, inside the same atomic file. Replays leave them alone. Automated smoke and validation modes cannot start a trial. Do not upload these files.

- The video window covers 60 seconds of compressed arrivals. The app allows another 0.5 to 3 seconds for callbacks. **Saved incomplete** means the accounting failed to settle. Check for hidden samples, GPU timestamps missing, callback order errors, rejects, skips and replacements even on a settled trial.
- Use all received pictures as the denominator for display and deadline fractions. Presentation timing starts at local compressed input. Interarrival intervals refer to video, never gamepad events. Out-of-order callbacks are excluded from interval calculations. Gaps above 25 ms can include irregular arrivals or refresh behavior.
- Build 8 compares input intervals and display intervals for the same adjacent pictures. Only consecutive source numbers and increasing presentation and input timestamps qualify. A gap exceeds 25 ms. `adjacentBothGaps` counts pairs with a gap at both points. `regularInputPairs` counts input spacing of 12–21 ms, and `displayGapsWithRegularInput` counts the subset with display gaps. No causal attribution follows from a single pair.
- Build 11 counts a decoded picture retired on disconnect as `cancelled`. Totals can settle with cancellations. They receive no display credit. A superseded frame keeps its full wait. The new picture records exactly zero additional wait if the target transfers. The `receiveWork` report shows time spent inside compressed video callbacks, decoder admission waits and callbacks longer than 4 ms or one 60 Hz period. The `audioGapsHalfOccupied` subset counts PCM arrival intervals over 25 ms with at least half the gap occupied by synchronous video work. Check it alongside `audioArrivalGapsOver25ms`. A high fraction suggests inspecting local stalls. A low fraction leaves console delivery, network transit and other local work unresolved.
- Build 8 records drawable acquisition time for completed frames and positive GPU-finish-to-display intervals for matched callbacks. The in-memory match table has 16 entries. An unusually late callback can lose a timing sample after a collision. Check both sample counts. Build 10’s `replacedDrawableWaitMS` separately records positive waits on pictures superseded after drawable acquisition. Compare its count with `replacedAfterWait`. No source identifiers or timestamps persist.
- In build 10, `displayGrid120Hz` and `postGPUGrid120Hz` partition the two [timing distributions](../Experiments/Presentation/README.md#reading-results) around ideal refresh periods. A 24.99 ms interval and a 25.01 ms interval belong in the same three-period bin. Only the latter increments the original gap counter. Keep 25 ms arrival deadlines separate from display spacing.
- The legacy `recovered` counter counts pictures for which the library substituted another reference frame. It cannot measure successful forward error correction. `videoFECFailures` counts failed video repairs reported by the library, even without a later picture. A failure can also contribute to `lost`. Never sum the two. A subsequent dependent picture withheld until a keyframe may escape both counts. Presentation fractions describe only pictures reaching the app.
- `acceptedAudioFrames` counts PCM frames admitted to the ring. Compare with ordered sections of `renderedAudioFrames`, padding, rejections and drops. Divide `postPullQueueFrameSum` by `audioPulls` when positive for the mean depth remaining after a pull. Samples include prefill, recovery and retiring routes. Independent atomic reads can straddle a callback. Use sustained sections on one stable route and check for discontinuities before estimating drift. These fields cannot establish speaker time.
- The other counters span `counterSeconds`, including callback drain. The payload rate is a mean. Build 6 also summarizes individual 0.5–1.5 second samples that end within the minute. PCM pulled excludes padding. The report separates audio callback gaps above 25 ms, underruns, padded frames, rejected pushes and total discarded frames (including trims). Sampled queue depth can miss short extremes. Zero underruns alone cannot establish audible playback. Build 7 counts requests for Opus packet-loss concealment, decoder calls that produced no PCM and output sample-time jumps. It pairs gaps longer than 40 ms on the compressed video and decoded PCM callbacks when they overlap by at least 20 ms. Gaps are paired once. Timestamps are discarded. These counters cannot prove where delay originated. Listen and check synchronization separately. Peak resident memory covers the process lifetime.
- A coordinated live check without a passing idle preflight establishes functionality and can aid diagnosis. Controlled comparisons use the separate benchmark protocol.

### Optional live validation with a saved pairing

The following diagnostic commands contact the actual console. Use only during the agreed test. `--verify-standby` sends a targeted status query and waits for a matching rest response. It does not send a wake or rest command. `--verify-wake-and-quit` requires a matching console in standby at preflight. It requests wake, connects without controller input and shows video in a window. If the console is already awake when the attempt checks again, validation aborts. Only the attempt that requested wake may request rest, after 12 connected seconds and a successful presentation within the last two seconds. Loss or cancellation discards that permission. Validation never retries a lost session. Without evidence after 45 connected ticks it disconnects and leaves the console on. A local login prompt can still require the owner. Monitor the run. Verify the outcome with a separate standby check.

```sh
app="$HOME/Applications/LumaDeck.app/Contents/MacOS/LumaDeck"
"$app" --verify-standby </dev/null
"$app" --verify-wake-and-quit </dev/null
"$app" --verify-standby </dev/null
```

Only these two verification modes can use a compatible local registration when LumaDeck has no saved item. This requires an explicitly authorized private selection on standard input, with the address and exact console nickname on separate lines. The commands above close that input. The app reads just the matching registration through preferences, rejects ambiguous records and never reads a login PIN. Only a connected video session can save the selected registration in LumaDeck's own Keychain item. Do not dump the original settings, save personal inputs in scripts, or print registration material.

### Interactive acceptance

At each step check the observable result before moving on.

1. Confirm gameplay video, HDR negotiation, audio and fullscreen. After the baseline, toggle ⌘I. Check whether the audio consumer frame count advances and compare compressed video throughput with the stream request. The count excludes silence added by the ring. Reported loss and recovery come from the video callbacks. Check for missing transfer tags, stalls, repeated drops or persistent audio gaps. Compare shadows, highlights and HUD with the fallback under matched conditions.
2. Try USB and Bluetooth separately. Check sticks and Y direction, triggers, face buttons, menu and system buttons, touch release and motion. Unplug under input and verify neutral output and hot-plug recovery. Check adaptive effects and recovery after removing resistance.
3. Check output route changes, lip sync and drift. Change window scale and reconnect the display. Check content restrictions and login cancellation.
4. Disconnect with ⇧⌘D. Confirm the console remains on. Reconnect on demand. Confirm Mac sleep, interrupted startup, silent network loss and generic termination never send rest. Verify rapid failures stop after five retries and stale frames cannot resurface. In build 10, repeat after ten minutes of sustained visible playback. An isolated retry should start at one second and never wake the console.
5. Only with the owner ready to end play, check connected ⌘Q and confirm the console actually enters rest. A successful enqueue does not prove this. Relaunch from Finder and test targeted wake.
6. Collect controlled trials, matched 30–60 minute thermal runs and a multi-hour candidate session. Never capture or publish personal footage or session reports. Keep the previous Dock workflow until the owner accepts the result.

## Away checks

### PSN without an account or console

After preparing dependencies in the isolated export, run these [offline checks](../Experiments/PSN/README.md).

```sh
swift test -j 3 --filter PSN
swift test --scratch-path .build/swift-thread -j 3 --sanitize thread --filter PSN
Experiments/PSN/check.sh
Experiments/PSN/check.sh sanitize
Experiments/PSN/check.sh thread
```

None of these checks opens a browser, the Keychain or a connection. Client values in tests are synthetic.

The Swift tests use a hidden menu, synthetic sign-in addresses and client values, temporary in-memory grants and injected account and transport operations. Sixteen Connect scenarios include a slow local PS5, an overlapping subnet with and without a link, interrupted lookup, a wake-disabled return to LAN and a timeout after a possible wake. Separate tests cancel during link selection and immediately after a completed rotation. The five C binaries cover playback initialization, control setup, registration, device-list parsing and the pinned notification loops. They replace the network operations and force failures, stop and late completion. Sanitizers instrument the test translation units. Do not provide account details, credentials or real responses to these tests.

The first real sign-in is the owner's to run. The setup form, the browser step and the paste sheet have no automated coverage. Coordinate login and device listing separately from the first console request. Confirm the local pair still works. Test a known idle, awake console first. Coordinate any standby test separately, then verify busy refusal, remote play over hotspot and Wi-Fi, disconnect, quit and return to direct play. Check telemetry for actual presentations and delivery. Never paste a sign-in address, client value or sign-in response into a terminal or chat. A failed PSN setup leaves the library's error and warning lines in `~/Library/Application Support/LumaDeck/psn-setup.log`. Treat it as a private log.

### PSN sign-in check

`LumaDeck --check-psn` runs without a window. It reads the saved pairing and PSN sign-in, asks PlayStation which permissions the sign-in holds, opens the notification channel and an empty PSN session, prepares the local offer a connection would post, then removes everything. The offer step asks public STUN servers for this network's outside address and is never posted. It names no console and sends no console request or wake. It cannot show whether the PS5 is reachable from the current network. `--check-psn renew` renews the sign-in first. The check also examines a link whose sign-in carried no device identifier, which Connect refuses to use. Output is masked: permission names, the library's progress lines and, on refusal, the status and descriptive headers of the same request. Run the installed, personally signed executable. Another signature makes macOS ask for Keychain access. This uses the owner's real sign-in, so run it only for the owner.

### WireGuard

`swift test -j 4 --filter testHomeConsoleBehindASystemVPNRoute` covers a console whose home address a system VPN routes elsewhere. Run `Scripts/away.sh test` for the encrypted local test, `Scripts/away.sh race` for race instrumentation and `swift test -j 4 --filter AwayTests` for synthetic imports, route choice, request budgets and aggregate privacy. Two temporary WireGuard peers exchange synthetic traffic over loopback with fresh random keys. No real router, PS5 or saved credentials participate. The full check also exercises the playback summarizer. Only a request category and bitrate enter its new stream request list.

For local setup the installed app can also accept a bounded export on standard input with `--import-away`. This explicit mode only adds a new Keychain entry. It requires an existing pairing, refuses replacement, opens no connection, and exits. Never put secrets in arguments, scripts, output or Git. Use the in-app menu for replacement and removal. Keep testing data synthetic.

The Build 14 loopback checks include a silent first address, both family orders, an unrelated peer, a check with no console route, a cancelled TCP dial and a full Darwin datagram queue. Run `python3 -B Experiments/Playback/test_payload.py` to check the queue model and `python3 -B Experiments/Playback/payload.py` to reproduce the [six synthetic Main10 trials](BENCHMARKS.md#synthetic-main10-payloads). The latter uses temporary files, software encoding and software decoding. It does not open a display.

### Router-only check

This step sends real traffic to the chosen WireGuard server. Run only with the owner's fresh peer. Never use a shared export. Revoke it at the router and generate a replacement privately. Keep all addresses, files, QR images and keys local. Use the file picker with no saved command arguments.

1. Check for a global WAN IPv6 address at home. For an IPv6-only server, check that the tethered **Mac** has usable IPv6 on the external network. If either is missing, record the unmet prerequisite. An IPv4-only hotspot cannot establish this path.
2. With LumaDeck closed, use the local preview's **Check Home Router.command** in `.build/away-preview`. The equivalent command from the project root is `open -n "$PWD/.build/away-preview/LumaDeck.app" --args --check-router`. Opening the app without this option can wake the PS5. The installed Build 13 does not support this mode.
3. Select the fresh peer. If necessary, supply the global WAN IPv6 address or a DNS name in the optional field. The port comes from the file. Wait for an authenticated response. Select **Done** for a read-only trial. **Save Connection** is a separate explicit request to replace the saved away entry. It requires a valid local pairing and allowed console route.
4. Record only the outcome and address family. A success proves a working WireGuard exchange from this network. A timeout can also mean a stale address, incorrect peer, blocked UDP or an unsupported server. Recheck the prerequisites and repeat once on a second independent IPv6-capable network before shelving this path. No result proves PS5 access, wake, media quality or reachability from other networks.

### Coordinated console tests

Coordinate each live step separately. The existing `--verify-standby` and `--verify-wake-and-quit` modes contact the PS5 over the system route. They do not validate the embedded router path. When ready to test playback, check the matching awake console first, then separately test rest and wake. Check login if requested, first picture, sound, input, the path in ⌘I and automatic playback recording. Disconnect with ⇧⌘D. Separately verify local play at the home bitrate and the absence of unnecessary router access. Do not interrupt play to test network changes. Console-side encoding and real internet behavior require independent observation.
