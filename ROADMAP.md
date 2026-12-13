# Roadmap

| Phase | State | Exit criterion still open |
| --- | --- | --- |
| 0 · Discovery | Complete for initial build | Recheck capabilities after OS or Xcode changes |
| 1 · Foundation | Complete | Keep pins and build reproducible |
| 2 · HDR replay | Working | Verify output on representative moving footage and against a reference monitor if available |
| 3 · Experiments A–F | Implemented as probes or prototypes | Controlled comparison, real compute placement, image quality and efficiency |
| 4 · Local streaming | Wake, stream and return to standby verified in a short coordinated test | Ordinary launch access, Link Device, already-awake launch, interruption and recovery |
| 5 · Audio and controller | Received live PCM, one initial underrun | Physical USB and Bluetooth, feedback, audible playback, route changes and drift |
| 6 · Native UX | Installed preview, normal launch could not reach console | Allow Local Network locally, verify fullscreen, shortcuts and exit across system events |
| 7 · Qualification | Open | Matched moving content, controlled deadline tests, power and thermal soak, stability |
| 8 · Installation | Side-by-side installed | Owner acceptance. Preserve the original installation and Dock |

## Highest-value next steps

1. Verify the standalone app's Local Network permission with the owner at the Mac. Retry from Finder with the existing Keychain pairing. Complete [coordinated live acceptance](TESTING.md) when the owner is available. Validate the single playback renderer first. Keep model and scheduling comparisons in the offline lab.
2. Follow the [three independent review proposals and stop conditions](COUNCIL.md). Run the [paired display trials](Experiments/Presentation/README.md) with a free display and machine. Compare arrival-driven and display-link-gated submission on identical geometry, including source timing error. Review both deadline counts and latency, then extend promising candidates.
3. Inspect clean aperture and per-frame static HDR metadata on the live stream. Add geometry handling for padded buffers if encountered. Compare chroma reconstruction and the 2× luma downsample at true output dimensions. Match exposure, gamma and range before reviewing blind crops.
4. Measure thermal drift and sustained headroom. Keep adaptive thresholds in the lab until their effects on fidelity are quantified. Defer tracing the slow full-size Core ML configuration until a substantially different implementation earns a new trial. Measure active tile coverage during real gameplay before tuning the implementation.
5. Verify A/V drift and controller feedback on real devices, add a bounded drift correction only if measurements justify it, then perform the multi-hour run. Re-review changes before promoting the build.
