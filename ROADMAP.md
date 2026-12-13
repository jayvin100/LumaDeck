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

1. Verify the standalone app's Local Network permission with the owner at the Mac. Retry from Finder with the existing Keychain pairing. Complete [coordinated live acceptance](TESTING.md) when the owner is available. Keep the current fixed Spatial default until there is matched evidence.
2. Run the [paired display trials](Experiments/Presentation/README.md) with a free display and machine. Compare arrival-driven and display-link-gated submission on identical geometry, including source timing error. Review both deadline counts and latency, then extend promising candidates.
3. Inspect clean aperture and per-frame static HDR metadata on the live stream. Add geometry handling for padded buffers if encountered. Compare chroma reconstruction and the 2× luma downsample at true output dimensions. Match exposure, gamma and range before reviewing blind crops.
4. Measure thermal drift and sustained headroom. Test Adaptive only after calibrating fixed modes. Trace actual Core ML placement and conversion cost. Consider direct output, tiled seven-pixel halos or caching only where there is a measured reason to do so.
5. Verify A/V drift and controller feedback on real devices, add a bounded drift correction only if measurements justify it, then perform the multi-hour run. Re-review changes before promoting the build.
