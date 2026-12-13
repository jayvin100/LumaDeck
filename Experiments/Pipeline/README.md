# Offscreen integration trial

Use `Experiments/Pipeline/run.sh verify Playback` for a correctness pass. No timing results are printed by verification. The benchmark command is `LUMADECK_BENCHMARK=1 Experiments/Pipeline/run.sh bench Playback`. It builds before taking the common idle gate. Use Advanced as the full 16-channel reference. Direct bypasses neural reconstruction. Spatial is the 8-channel control. MetalFX is available only here. Do not run multiple candidates concurrently.

This lab compiles the actual production Swift decoder, replay reader, Metal plane mapper, models and final compositor. A test-only resource lookup resolves shaders next to the executable. One 120-picture 1080p60 HEVC fixture warms up the path. Three subsequent passes use the same decoder, private GPU allocations, source bytes and 3024×1964 RGBA16Float output. The compositor fits a 3024×1701 picture. All frames must be video-range P010 with a full 1080p clean rectangle, PQ and a BT.2020 output color space. The report counts the frames for which both static HDR blocks are present.

- `gpuMS` measures one command buffer including all selected neural dispatches, chroma, luma, matrix, transfer conversion and offscreen rendering.
- `arrivalToCallbackMS` measures synthetic AU submission through entering the serialized decoded callback. It can include previous-frame backpressure.
- `arrivalToWaitReturnMS` measures from that same input to return from the GPU wait, including host scheduling delays. This diagnostic drain is specific to this experiment. The app uses asynchronous completion.
- Quantiles are the upper edge of 0.125 ms bins. Values above the histogram range are counted separately. Variance is population variance.

There is no drawable, Core Animation tone mapping, real console traffic, display scanout or controller input. Timings cannot establish presentation deadlines or button-to-photon latency. The trial intentionally processes every frame, so it measures a different scheduling policy than the app's latest-frame mailbox. The player resets its phase on large source delays. Always check real presented times separately. Retain the generated fixture hash, preflight output, process conditions and unfavorable results when recording trials.

## Whole-renderer comparisons

- `LUMADECK_BENCHMARK=1 Experiments/Pipeline/compare.sh` compares fixed dense mapping, selective mapping and dense Winograd 2×2.
- `LUMADECK_BENCHMARK=1 Experiments/Pipeline/engines.sh` compares the control, production playback, direct conversion and a complete MetalFX HDR path. Each script uses one idle preflight for the entire serial sequence. Each timed process prints the 360 raw synthetic GPU and wait samples only after its final drain.
- `Experiments/Pipeline/run.sh appearance MetalFX` is an untimed output comparison. Swap in Direct or Playback as controls. MetalFX gets extended linear BT.2020 at source resolution, scales HDR into 3024×1701, then places the result into the same letterboxed target as all other paths. The GPU compares each RGB channel inside the viewport against the dense renderer after applying the PQ curve, scaled to 0–1023. It counts pixels with any channel over four steps of absolute difference and pixels with any negative candidate component. Negative components are clamped for the PQ calculation. A discrepancy measures distance from the reference appearance. Neither this comparison nor a match on uniform patches establishes a perceptual winner.

## Single-pass cubic trial

`Experiments/Pipeline/run.sh appearance Cubic` uses the same output, matrix, range expansion, chroma siting and transfer function as playback. The fragment shader samples a 4×4 neighborhood of each plane using separable Catmull–Rom weights. It clamps each reconstructed component to the extrema of the four enclosing texels to limit overshoot. All work runs in the final pass at the 3024×1701 viewport, with no intermediate luma or RGB image. This filter changes the image.

Use `LUMADECK_BENCHMARK=1 Experiments/Pipeline/cubic.sh >.build/cubic.log 2>&1` then `python3 Experiments/Pipeline/summarize.py .build/cubic.log` for the paired dense comparison. The same summarizer handles `engines.sh` output. It expects complete forward and reverse trials and pools 720 samples per cell using nearest-rank percentiles.
