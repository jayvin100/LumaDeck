# Native FSRCNNX experiment

The two original shaders under [Models](Models) come from [chiaki-ng at f30da0a](https://github.com/chiaki-ng/chiaki-ng/tree/f30da0aaeb96fc0026cc03683153f682352e7d7c/gui/res/shaders). Both credit igv, 2017–2021, under LGPL-3.0-or-later. The [app resource directory](../../Sources/LumaDeck/Resources/Neural) contains the license texts and modification notice. The Python generator and independent reference were adapted from the earlier local Metal experiment. They require only Python 3's standard library.

Run these commands at the repository root.

- `Scripts/neural.sh` verifies source hashes and generates the two Metal resources before a package build. No weights are downloaded.
- `Scripts/neural.sh verify` checks the production Swift encoder in isolation. It generates temporary resources and a standalone executable, computes five 19×13 fixtures per model, and checks all 38×26 output samples against a scalar evaluator of the original GLSL taps. The checker uses FP64 arithmetic and rounds to FP16 at the original texture boundaries. The gates are RMSE below 0.003 and maximum absolute error below 0.015 in normalized luma units. These are regression bounds from the prototype, not thresholds for visual equivalence.
- Only after checking idle load, power, brightness and thermal conditions and excluding competing builds or GPU activity, use `LUMADECK_BENCHMARK=1 Scripts/neural.sh bench`. Record those conditions and allow cooldown between invocations. The opt-in flag is an operator acknowledgement. After compiling, the script requires a fresh idle gate before each variant.

## Encoding

Feed a full-resolution P010 R16Unorm or eight-bit R8Unorm luma plane to the first layer. The application samples normalized codes before expanding nominal video range or applying a transfer curve. Each thread computes all channels at one source pixel. The encoder dispatches extraction, four mapping layers with the residual path fused into the fourth, and a subpixel convolution with a fused 2× shuffle. Preserve all trained weights and the original shuffle index `xParity * 2 + yParity`.

The source-to-output receptive field has a radius of seven source pixels from one 5×5 and five 3×3 neighborhoods. Layers clamp at their own image edges. A future tiled path must retain this halo at internal tile boundaries. Three private RGBA16Float feature arrays hold skip and alternating results. One private R16Float texture holds the 2× output. Consumers must finish reading each output in submission order on the same queue before the next invocation overwrites it.

## Numerical check on 2026-12-13

On the development M4 Pro, the 16-channel all-half prototype missed the prior RMSE gate on a black/white checkerboard (0.003382). Using FP32 weights and arithmetic for the first and last kernels reduced this to 0.002478. Both app models passed all five fixtures, as did the optional all-FP32 arithmetic variant. All variants use half storage. The table reports the worst results over texture, horizontal ramp, two impulses including one at the corner, checkerboard and eight-bit constant input.

| Arithmetic | Worst RMSE | Worst absolute error |
| --- | ---: | ---: |
| Spatial, 8-channel FP16 | 0.002324 | 0.008789 |
| Advanced, 16-channel mixed | 0.002478 | 0.011230 |
| 16-channel FP32 | 0.000348 | 0.000977 |

Reproduce the old 16-channel shader with `python3 Experiments/Neural/generate.py 16 --half`. The two precision options leave the application resources untouched when run without redirection.

## Timing scope

The microbenchmark uses one synthetic resident 1920×1080 packed luma input, a 3840×2160 result, one command buffer at a time, 12 warmups and 120 measurements per repeat. It runs three repeats per variant in fixed order. GPU end minus start covers all six compute dispatches. The report includes nearest-rank percentiles and population variance. Excluded work includes decode, chroma, HDR mapping, final resampling and display presentation. Run order and warmup can confound cross-model comparisons. Use independent, balanced trials with matched starting conditions for a performance decision. Hardware timing, complete rendering quality, perceived similarity to libplacebo, HDR accuracy, moving gameplay and sustained power require separate qualification.
