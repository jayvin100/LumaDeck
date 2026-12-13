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

## Highest-value next steps

1. Continue [coordinated live acceptance](TESTING.md) when the owner is available. Live results varied across repeated runs of build 7. Confirm normal Keychain access after installation, uninterrupted automatic statistics and the partial section on disconnect. Check adjacent source and display intervals on build 11. Measure delivered bitrate, failed repairs and audio stability with [corrected packet counting](BENCHMARKS.md#audio-feedback-and-teardown). On recurring pauses compare audio gaps with the new receive callback and decoder wait counters. Time outside the callback includes the console, network and local receive processing. Compare with the owner’s experience of crackle and synchronization. Keep model and scheduling comparisons in the offline lab.
2. Follow the [independent review proposals and stop conditions](COUNCIL.md). A [120 Hz request alone](BENCHMARKS.md#fullscreen-refresh-request) missed more deadlines. Compare immediate playback with earlier reconstruction and late composition on the [production fullscreen surface](Experiments/Presentation/README.md#window-and-process-activity). Measure remaining deadline budget when GPU work finishes, input clock error, displayed spacing and latency across arrival phases. Repeat the selective and dense controls in the same idle window.
3. Inspect clean aperture and per-frame static HDR metadata on the live stream. Add geometry handling for padded buffers if encountered. Use the [paired HQ reference](Experiments/Parity/README.md) on additional scenes to isolate chroma reconstruction, HDR peak handling and the 2× luma downsample at true output dimensions. Match exposure, gamma and range before reviewing blind crops.
4. Measure thermal drift and sustained headroom. Keep adaptive thresholds in the lab until their effects on fidelity are quantified. Defer tracing the slow full-size Core ML configuration until a substantially different implementation earns a new trial. Measure active tile coverage during real gameplay before tuning the implementation. The [cooperative variant](BENCHMARKS.md#selective-playback-and-matched-costs) helped motion while regressing the mixed p95. Compare [strip processing](Experiments/Strips/README.md) including halo overhead and the timing of first movement after stills.
5. Verify A/V drift and controller feedback on real devices, add a bounded drift correction only if measurements justify it, then perform the multi-hour run. Re-review changes before promoting the build.
