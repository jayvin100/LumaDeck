# Paired HDR rendering

This standalone check compares two rendering paths using the same decoded P010 frames. Neither the app nor its package depends on Vulkan, MoltenVK or libplacebo. The lab requires local libplacebo 7.387.0, pkg-config and the MoltenVK Vulkan driver.

```sh
LUMADECK_FULL_REFERENCE=1 Experiments/Reference/run.sh
Experiments/Parity/run.sh verify
Experiments/Parity/run.sh verify --fixed-peak
Experiments/Pipeline/run.sh truth Playback
```

`build` only compiles. The default `check` runs the same pixel verification after an idle preflight. All operations are untimed. Keep clients closed during the test. The result includes GPU readback, extra copies and synchronization. Never use elapsed time for speed comparisons.

## Procedure

- [Generate the matched input and originals](../Reference/README.md). Require the full 120 RGB originals for comparisons of adjacent frames. The shorter option samples at 100 ms intervals and reports 18 within-shot pairs.
- VideoToolbox decodes the synthetic clip once with one outstanding frame. Pass that buffer to the production selective 16-channel renderer and to a reference using libplacebo's high-quality preset with the original pinned 16-channel FSRCNNX shader. The reference uploads each P010 plane at its actual stride. Both paths use limited-range BT.2020 PQ, left chroma siting and a 3024×1701 active viewport.
- The old integration selects the 16-channel hook at ≥1.2× and the shader requires >1.3× on both axes. This experiment uses 1.575×. Check the hook digest and require libplacebo pass reports for feature extraction, mapping, aggregation, debanding, EWA Lanczos Sharp and Hermite on every frame. The first pass list is printed for inspection. The reference disables frame mixing and uses matching HDR10 source and destination metadata. The default can still apply peak detection and tone mapping. The fixed-peak control disables peak detection.
- Compare the native FP16 extended-linear result after conversion back to PQ, and the reference's 16-bit normalized PQ result, against independent 10-bit RGB originals. The [shared scorer](../Pipeline/Truth.swift) excludes letterboxing, pools squared errors across channels and verifies both SHA-256 digests. Use the two aggregate lines only after a successful exit. Check the native result separately with the ordinary pipeline.
- For each same-shot pair, subtract the prior signed RGB reconstruction error at each coordinate from the current signed error. Pool these differences as `deltaRMSE` and separately as `hudDeltaRMSE` inside the stationary HUD. The cut is excluded. Both scores use PQ code units. Moving objects can affect this fixed-coordinate measurement. It cannot isolate shimmer or measure display cadence.

## Limits

This is an offline reconstruction of the HQ rendering settings. It excludes the old application’s Qt integration, live configuration, swapchain, OS tone mapping, panel response and timing. One synthetic scene cannot establish general perceptual quality. See [the results](../../BENCHMARKS.md#paired-hdr-rendering).
