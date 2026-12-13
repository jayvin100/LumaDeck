# Offscreen integration trial

Use `Experiments/Pipeline/run.sh verify Advanced` for a correctness pass. No timing results are printed by verification. The benchmark command is `LUMADECK_BENCHMARK=1 Experiments/Pipeline/run.sh bench Advanced`. It builds before taking the common idle gate. Substitute Spatial or Direct to vary one parameter. Do not run multiple candidates concurrently.

This lab compiles the actual production Swift decoder, replay reader, Metal plane mapper, models and final compositor. A test-only resource lookup resolves shaders next to the executable. One 120-picture 1080p60 HEVC fixture warms up the path. Three subsequent passes use the same decoder, private GPU allocations, source bytes and 3024×1964 RGBA16Float output. The compositor fits a 3024×1701 picture. All frames must be video-range P010 with a full 1080p clean rectangle, PQ and a BT.2020 output color space. The report counts the frames for which both static HDR blocks are present.

- `gpuMS` measures one command buffer including all selected neural dispatches, chroma, luma, matrix, transfer conversion and offscreen rendering.
- `arrivalToCallbackMS` measures synthetic AU submission through entering the serialized decoded callback. It can include previous-frame backpressure.
- `arrivalToWaitReturnMS` measures from that same input to return from the GPU wait, including host scheduling delays. This diagnostic drain is specific to this experiment. The app uses asynchronous completion.
- Quantiles are the upper edge of 0.125 ms bins. Values above the histogram range are counted separately. Variance is population variance.

There is no drawable, Core Animation tone mapping, real console traffic, display scanout or controller input. Timings cannot establish presentation deadlines or button-to-photon latency. The trial intentionally processes every frame, so it measures a different scheduling policy than the app's latest-frame mailbox. The player resets its phase on large source delays. Always check real presented times separately. Retain the generated fixture hash, preflight output, process conditions and unfavorable results when recording trials.
