# Actual presentation experiment

This standalone offline harness compiles the production Replay, VideoDecoder, Renderer, Timing, shaders and Metal layer path. It contains no session or controller code. It draws the generated fixture in a borderless, screen-sized test window with a 3024×1964 backing extent. It is separate from the app's native full-screen transition. Run only when the display is available. A fully occluded window during playback invalidates a run. Partial obstruction is possible.

```sh
Experiments/Presentation/run.sh verify Playback arrival
Experiments/Presentation/run.sh verify Playback link
LUMADECK_BENCHMARK=1 Experiments/Presentation/run.sh compare
```

The first commands check callback accounting without reporting timing. The last runs Playback arrival, Playback link, the dense 16-channel reference with arrival, and then the reverse order. Each candidate must pass a fresh idle gate. A gate failure stops the series. To retry one candidate use `LUMADECK_BENCHMARK=1 Experiments/Presentation/run.sh bench Advanced arrival`. Keep raw output in ignored storage.

- **Arrival** submits each decoded image immediately to the production renderer's latest-frame mailbox. **Link** adds a one-image holding slot before that mailbox and releases at most one new image per AppKit CADisplayLink tick, requesting 60–120 Hz with 120 preferred. This tests gating the input. It does not test CAMetalDisplayLink drawable delivery or a single mailbox controlled by display deadlines.
- Warm up with one 120-frame clip. The next five cycles give 600 due frames per timing run. Use actual drawable presentation times from the renderer. Count each source once, with missing frames staying in the denominator. Every source must decode and end up replaced, presented or skipped, with valid GPU timings for submitted frames. The trial fails if callbacks do not drain. A startup self-test checks artificial late source, replacement, skipped and warmup cases.
- For measured source index `i` starting at zero, use `firstArrival + i/60` as the nominal source time. `scheduledOnePeriod` and `scheduledTwoPeriods` count actual presentations no later than one and two 60 Hz periods past that time. Late replay input can cause misses. `maxSourceLatenessMS` reports its largest lag. These are synthetic budgets, independent of display phase.
- Separately, `withinOnePeriod`, `within25ms` and `withinTwoPeriods` count presentations within each budget measured from the actual compressed input callback. Neither timeline includes network, encoder, game or input. `latencyMS` includes only displayed images. `intervalMS` is the gap between consecutive measured presentations. Percentiles use 0.125 ms upper bin edges. Timing variance is population variance.
- Filter callback counts and once-per-second load samples to the first and last measured arrivals. CPU consumption in cores is the difference in process CPU seconds divided by elapsed sample time. Peak RSS includes setup. GPU utilization is system-wide and device-specific. Report missing counters as unavailable. Thermal state is categorical. Sampling on the main run loop can itself affect the link test. Do not interpret callback counts as refresh rate or a short trial as thermal stability.

For a separate, shorter comparison of immediate delivery on both inputs, use `LUMADECK_BENCHMARK=1 Experiments/Presentation/paired.sh`. This takes one preflight and then runs eight sequential processes in balanced order. The screen is occupied for about 100 seconds. Each cell has 1,200 due frames across two launches. Keep this screening separate from longer per-run qualification with fresh preflights.
