# Apple upscaling experiments

These isolated macOS tools use generated data. They do not open a stream, access user settings or change the app. Run one command at a time from the project root using Xcode 27.2 and Python 3. The only build products are under `.build/apple-lab`. No Python packages are required.

```sh
Experiments/Apple/run.sh probe
Experiments/Apple/run.sh verify
Experiments/Apple/run.sh plan 16 all fp16
Experiments/Apple/run.sh plan 8 all fp16
Experiments/Apple/run.sh fx
```

`verify` includes the capability probe, one MetalFX correctness pass and all 16 small Core ML checks. `plan` uses the full resolution without predicting a frame. It accepts channels `8` or `16`, compute policy `cpu`, `cpu-gpu`, `cpu-ane` or `all`, then weight storage `fp16` or `fp32`.

## A. Core ML and Neural Engine

[convert.py](convert.py) reads the [pinned GLSL](../Neural/Models) and emits a Core ML neural network using [Apple's v9.0 model format](https://github.com/apple/coremltools/tree/9.0/mlmodel/format). The model uses Float16 NCHW arrays, explicit replication padding before each spatial convolution, all trained channels and biases, PReLU, the feature residual and the original shader's pixel ordering mapped to depth-to-space. The two weight encodings test storage precision. Arithmetic precision follows the selected runtime.

The generated FSRCNNX x2 8-0-4-1 and 16-0-4-1 models are adaptations dated 2026-12-13 of igv's 2017–2021 work. They retain the original copyright and LGPL-3.0-or-later terms in their metadata. See [third-party notices](../../THIRD_PARTY_NOTICES.md) for the source and license texts.

**Correctness on 2026-12-13** on Apple M4 Pro, macOS 27.2.1, SDK 27.2. All 16 combinations passed [the scalar GLSL reference](../Neural/verify.py) on the 19×13 texture fixture, comparing all 38×26 outputs including the edges and shuffle. Worst observed RMSE was 0.000282 and worst absolute error was 0.001221 in normalized luma. The acceptance limits are 0.003 and 0.015 respectively. These checks establish agreement on one synthetic pattern.

For 1920×1080 FP16 weights, [MLComputePlan](https://developer.apple.com/documentation/coreml/mlcomputeplan-1w21n) preferred ANE for all 20 layers of both widths with `all`. The 16-channel model preferred ANE with `cpu-ane` and GPU with `cpu-gpu`. The 19×13 `cpu-gpu` plan instead preferred CPU. The [compute policy](https://developer.apple.com/documentation/coreml/mlcomputeunits) allows fallback. No trace has confirmed the device used during inference. For an adoption decision, capture a separate Instruments Core ML trace for each full-size policy, inspect actual device usage and fallback across predictions, and keep traced runs out of timing results. A joint GPU/ANE trial can use `all` with independent Metal work. Core ML has no dedicated GPU-plus-ANE-only policy in this SDK.

A [Metal 4 machine learning pass](https://developer.apple.com/documentation/metal/machine-learning-passes) is another path for the same model. It requires packaging, tensor bindings, a scratch heap, and dependencies around the ML stage. On this installation `xcrun --find metal-package-builder` failed and `xcrun metal -v` reported a missing Metal Toolchain. No tools were installed. The Core ML experiment uses `coremlcompiler` independently. Before integrating, measure P010 extraction to FP16, output consumption in Metal, synchronization, memory traffic, power and presentation deadlines in the same pipeline as the native model.

## B. VideoToolbox low-latency super resolution

The hardware reported [low-latency SR](https://developer.apple.com/documentation/videotoolbox/vtlowlatencysuperresolutionscalerconfiguration) support. The 1920×1080 query returned an empty scale list. The measured capability limits follow.

| Scale | Maximum side | Maximum pixels |
| --- | ---: | ---: |
| 1.5× | 1280 | 1,638,400 |
| 2× | 960 | 921,600 |
| 4× | 480 | 230,400 |

At 1280×720, 960×540 and 480×270 every advertised configuration required `420v` (8-bit video range) for both input and output. The current hardware/OS combination therefore excludes this path for 1080p Main10. No frames were downconverted or timed. Rerun the probe after an OS change. If 1080p and `x420` become available, prewarm a `VTFrameProcessor` session off the UI and rendering threads, verify destination requirements and PQ metadata, then test HDR patterns and moving detail before considering live use.

## C. MetalFX Spatial

The standard and Metal 4 support queries returned true. [Spatial.swift](Spatial.swift) uses [MetalFX Spatial](https://developer.apple.com/documentation/metalfx/mtlfxspatialscaler) with `.hdr`, linear RGBA16Float input at 1920×1080 and private output at 3024×1701. It honors both texture usage masks, then blits once for validation. The output had finite RGB everywhere. In eight patch interiors, excluding a 32-pixel border, maximum absolute channel error was 0.04296875 in the patch at 4× reference white. The tolerance per patch is the greater of 0.002 or 2% of its largest component. This tests extended range and basic channel preservation. The ramp and diagonal bars lack a perceptual score. PQ conversion, display tone mapping, fine moving detail, flicker, latency and power still need matched end-to-end tests. Temporal MetalFX would require additional motion and depth inputs.

## Optional isolated measurements

No timings were collected as part of this correctness run. Pause competing workloads, inspect system use, hold brightness and power conditions fixed, and allow cooldown between runs. Each invocation also runs the shared [idle gate](../../Scripts/idle-gate.swift). Request one candidate at a time.

```sh
LUMADECK_BENCHMARK=1 Experiments/Apple/run.sh bench-ml 16 cpu-ane fp16
LUMADECK_BENCHMARK=1 Experiments/Apple/run.sh bench-fx
```

Each timed path uses one outstanding request, an initial validation request, 12 warmups and 120 samples. It prints nearest-rank p50/p90/p95/p99, sample variance and the raw milliseconds. Repeat under identical conditions and vary trial order. Core ML measures synchronous prediction wall time with a resident synthetic 1920×1080 FP16 luma array and a 3840×2160 output. MetalFX measures command buffer GPU time for scaling resident synthetic RGBA data only, excluding validation readback. These use different source patterns and timing boundaries. Compare each to its own variants only. Complete rendering, presentation, thermal stability and gameplay remain separate evaluations.
