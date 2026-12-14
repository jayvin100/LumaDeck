# Paired HDR rendering

This standalone check compares two rendering paths using the same decoded P010 frames. Neither the app nor its package depends on Vulkan, MoltenVK or libplacebo. The lab requires local libplacebo 7.387.0, pkg-config and the MoltenVK Vulkan driver.

```sh
LUMADECK_FULL_REFERENCE=1 Experiments/Reference/run.sh
Experiments/Parity/run.sh verify
Experiments/Parity/run.sh verify --fixed-peak
Experiments/Pipeline/run.sh truth Playback
```

`build` only compiles. The default `check` runs the same pixel verification after an idle preflight. Pixel verification is untimed. Keep clients closed during the test. Pixel comparisons include GPU readback, extra copies and synchronization. Never use elapsed time from that path for speed comparisons.

## Lower-rate input

In a separate ignored lab directory with local links to the project’s `Scripts` and `Experiments` directories, create `.build/reference-work` and copy the generated `scene` executable there. Run `LUMADECK_FULL_REFERENCE=1 LUMADECK_REFERENCE_RATE=10M python3 -B Experiments/Reference/encode.py` from the lab directory. Verify that the RGB manifest digest matches the standard full reference. Use the already built parity executable with the same Vulkan driver environment from this directory. This keeps the original 40M pair intact. Running the encoder in the main working directory replaces that pair.

## Procedure

- [Generate the matched input and originals](../Reference/README.md). Require the full 120 RGB originals for comparisons of adjacent frames. The shorter option samples at 100 ms intervals and reports 18 within-shot pairs.
- VideoToolbox decodes the synthetic clip once with one outstanding frame. Pass that buffer to the production selective 16-channel renderer and to a reference using libplacebo's high-quality preset with the original pinned 16-channel FSRCNNX shader. The reference uploads each P010 plane at its actual stride. Both paths use limited-range BT.2020 PQ, left chroma siting and a 3024×1701 active viewport.
- The old integration selects the 16-channel hook at ≥1.2× and the shader requires >1.3× on both axes. This experiment uses 1.575×. Check the hook digest and require libplacebo pass reports for feature extraction, mapping, aggregation, debanding, EWA Lanczos Sharp and Hermite on every frame. The first pass list is printed for inspection. The reference disables frame mixing and uses matching HDR10 source and destination metadata. The default can still apply peak detection and tone mapping. The fixed-peak control disables peak detection.
- Compare the native FP16 extended-linear result after conversion back to PQ, and the reference's 16-bit normalized PQ result, against independent 10-bit RGB originals. The [shared scorer](../Pipeline/Truth.swift) excludes letterboxing, pools squared errors across channels and verifies both SHA-256 digests. Use the two aggregate lines only after a successful exit. Check the native result separately with the ordinary pipeline.
- For each same-shot pair, subtract the prior signed RGB reconstruction error at each coordinate from the current signed error. Pool these differences as `deltaRMSE` and separately as `hudDeltaRMSE` inside the stationary HUD. The cut is excluded. Both scores use PQ code units. Moving objects can affect this fixed-coordinate measurement. It cannot isolate shimmer or measure display cadence.

## Limits

This is an offline reconstruction of the HQ rendering settings. It excludes the old application’s Qt integration, live configuration, swapchain, OS tone mapping, panel response and timing. One synthetic scene cannot establish general perceptual quality. See [the results](../../Docs/BENCHMARKS.md#paired-hdr-rendering).

## Isolated render cost

The separate cost runner uses the same models and color settings, with 3024×1701 render targets. The fixed-peak option applies only to the pixel experiment. Leave the reference manifest available to initialize the shared lab. Use the same clip for every paired comparison. The available inputs are `reference`, `fixture` and `motion`.

```sh
Experiments/Parity/run.sh check-cost reference
LUMADECK_BENCHMARK=1 Experiments/Parity/run.sh cost reference > .build/paired-cost.log 2>&1
```

The first command checks 120 consecutive pairs without timings. The second command runs under the serial idle gate. After 120 warmup pairs, every visit measures four loops of 120 frames, alternating which arm goes first on consecutive frames and reversing the order for the same picture on each loop.

Each pair uses one decoded P010 image. Before either timer starts, upload the reference planes, finish those uploads on the Vulkan device and create the native texture views. Time host calls through GPU completion for each renderer, including command setup, submission, synchronization and HQ pass checks. No output readback or pixel scoring occurs during the test. Require the full set of passes on every HQ image. Peak detection, tone mapping, filters, API cost and the final color representations differ between arms.

Compare the p95 of the two wall-time series and repeat with the same setup. The input runs without pacing and both render calls share the same hardware in sequence. This excludes decoding, staging, compositing by macOS and waiting for display. It cannot establish whole-client speed, GPU-only time, sustained 60 fps or controller latency.

After a successful run use `python3 Experiments/Parity/summarize.py .build/paired-cost.log`. It reports nearest-rank p95 values in ms and divides HQ p95 by native p95 for the full visit and by which renderer ran first. Each subgroup contains 240 samples. Skew between the two orders can reveal power-state or queue effects.
