# Dense Winograd experiment

These offline candidates apply Winograd F(2×2, 3×3) and F(4×4, 3×3) to the four 16-channel mapping layers of the full native reference. The trained model, feature extraction, residual projection, skip, PReLU and subpixel reconstruction are preserved. The [original model](../Neural/Models/FSRCNNX_x2_16-0-4-1.glsl) and its translated shader are © 2017–2021 igv, LGPL-3.0-or-later. See the [license notices](../../THIRD_PARTY_NOTICES.md). This adaptation was made on 2026-12-13.

Generate the candidate from the repository root in an isolated lab directory.

```sh
mkdir -p .build/dense/Neural
python3 Experiments/Dense/generate.py 16 > .build/dense/Neural/FSRCNNX-16.metal
```

Add `--float` to use FP32 transformed weights and dot products. Both variants compute the input and inverse transforms in FP32, store transformed patches and mapped residual inputs in half precision and use the production texture bindings. Use `dispatchThreads` at the input width and height with **16×8 threadgroups**. The tile indexing relies on that shape. A full group processes 32 output tiles across four slices. A partial group strides through the remaining tasks, including the final odd pixel. Each layer samples the halo from its own edge-clamped input.

Each four-pixel tile uses 16 transformed products per input/output channel pair instead of 36 direct products. This arithmetic count excludes the transforms, memory traffic, barriers, residual and other passes. Shared memory is 16 KiB per threadgroup, or 20 KiB with the fused residual. Reordering the computation changes rounding. Use all five [scalar reference cases](../Neural/README.md) and compare complete rendering and motion quality before adoption. See [measurements](../../Docs/BENCHMARKS.md) for reported results.

## Additional trials

- `Experiments/Dense/run.sh verify` generates both variants, tests five small patterns each and compares selective and full recalculation for each algorithm on both full-resolution clips.
- `Experiments/Dense/run.sh accuracy` additionally evaluates every reconstructed luma value against the direct mapping shader using FP32 arithmetic and FP16 feature storage. This is separate from the bitwise comparison, which only checks the reuse logic within each implementation.
- `LUMADECK_BENCHMARK=1 Experiments/Dense/run.sh bench` runs a matched gated comparison against dense. Use the lower-precision 2×2 and the FP32-dot 4×4 implementations. The latter has 36 transformed products per 16 outputs in each mapping, but significantly more transform work. The lower-precision 4×4 version failed the checkerboard bound.

Rounding propagates through a whole transform block. The original direct-convolution halo produced a different second picture for 4×4. The expanded masks conservatively allow N pixels for each mapping, one for final reconstruction, and two for initial extraction. Both transformed paths now match their own full recalculation. Keep these paths offline. See [results](../../Docs/BENCHMARKS.md) for performance and error.
