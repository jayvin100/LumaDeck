# Roadmap

| Phase | State | Exit criterion still open |
| --- | --- | --- |
| 0 · Discovery | Complete for initial build | Recheck capabilities after OS or Xcode changes |
| 1 · Foundation | Complete | Keep pins and build reproducible |
| 2 · HDR replay | Working | Verify output on representative moving footage and against a reference monitor if available |
| 3 · Experiments A–F | Implemented as probes or prototypes | Controlled comparison, real compute placement, image quality and efficiency |
| 4 · Local streaming | Ordinary launch, awake connection and video confirmed. Earlier wake and return to standby verified | Link Device, interruption and recovery |
| 5 · Audio and controller | Owner confirmed controller input. The owner reported better sound and motion on build 7. Interruptions still occurred in some trials | USB and Bluetooth separately, feedback, audible playback, route changes and drift |
| 6 · Native UX | Installed preview reaches the console on ordinary launch | Verify fullscreen, shortcuts and exit across system events |
| 7 · Qualification | Open | Matched moving content, controlled deadline tests, power and thermal soak, stability |
| 8 · Installation | Side-by-side installed | Owner acceptance. Preserve the original installation and Dock |
| 9 · Away from Home | Real PSN sign-in, PS5 link and console request work. The direct connection timed out on one outside network. Port guessing is installed and untried. WireGuard passed encrypted loopback checks | One away Connect on the owner's next trip, then wake, gameplay and return to LAN |

## Highest-value next steps

**Local play comes first while the owner is home.** Build 15 is installed with direct display, its own highlight roll-off and an 80,000 kbit/s home request. Next: the owner judges it on the laptop screen. Then test the remedies for the two system causes of stalls, [AWDL periods](BENCHMARKS.md#link-stalls) and [brightness ramps](BENCHMARKS.md#owners-session--2059-to-2129), and find out why Game Mode slows the GPU, since it also stops the widget sync that starts most AWDL periods.

**Away play waits for the next trip.** The [PSN implementation](../Experiments/PSN/README.md) shares the native player and handles one-time console selection, the final local recheck and joined stop. Sign-in follows chiaki-ng's flow with client values the owner enters once. The real sign-in, device list and console request work. The [direct connection](BENCHMARKS.md#psn-sign-in-with-the-chiaki-ng-flow) has not. Ask for one Connect away from home, then separate awake, standby, busy-console, hotspot, Wi-Fi and return-to-LAN tests. Keep the [router-only check](TESTING.md#router-only-check) independent. A PSN sign-in does not require a router export.

**Playback research.** The [synthetic payload trials](BENCHMARKS.md#synthetic-main10-payloads) isolate burst size and encoding error. [Matched full-resolution HDR scores](BENCHMARKS.md#hdr-at-away-request-rates) show that the lower rates increased highlight error on one scene. Next, compare additional motion and highlight patterns at equal measured throughput, and verify actual delivery before changing request rates.

1. Retain the [Build 12 live baseline](BENCHMARKS.md#build-12-live-baseline). In offline experiments vary synthetic frame sizes at a regular first-packet cadence and vary presentation phase separately. Compare spacing after regular and irregular input at matched mean delay. Check whether the earlier display-delay change recurs across fullscreen re-entry with the same renderer. A longer coordinated live run is still needed.
2. Follow the [independent review proposals and stop conditions](COUNCIL.md). A [120 Hz request alone](BENCHMARKS.md#fullscreen-refresh-request) missed more deadlines. Compare immediate playback with earlier reconstruction and late composition on the [production fullscreen surface](../Experiments/Presentation/README.md#window-and-process-activity). Measure remaining deadline budget when GPU work finishes, input clock error, displayed spacing and latency across arrival phases. Repeat the selective and dense controls in the same idle window.
3. Inspect clean aperture and per-frame static HDR metadata on the live stream. Add geometry handling for padded buffers if encountered. Use the [paired HQ reference](../Experiments/Parity/README.md) on additional scenes to isolate chroma reconstruction, HDR peak handling and the 2× luma downsample at true output dimensions. Match exposure, gamma and range before reviewing blind crops.
4. Measure thermal drift and sustained headroom. Keep adaptive thresholds in the lab until their effects on fidelity are quantified. Defer tracing the slow full-size Core ML configuration until a substantially different implementation earns a new trial. Measure active tile coverage during real gameplay before tuning the implementation. The [cooperative variant](BENCHMARKS.md#selective-playback-and-matched-costs) helped motion while regressing the mixed p95. Compare [strip processing](../Experiments/Strips/README.md) including halo overhead and the timing of first movement after stills.
5. Verify A/V drift and controller feedback on real devices, add a bounded drift correction only if measurements justify it, then perform the multi-hour run. Re-review changes before promoting the build.
