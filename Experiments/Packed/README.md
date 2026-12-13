# Packed 2× luma student

This offline experiment distills the existing [16-channel FSRCNNX teacher](../Neural/README.md) from synthetic input and output pairs. It leaves playback unchanged.

## Reproduce

From the repository root on Apple silicon, run these steps separately from any timed trial.

```sh
Experiments/Tutor/run.sh
Experiments/Packed/prepare.sh
Experiments/Packed/check.sh
```

The tutor creates the Python environment and 24 pairs under `.build/tutor`. Each pair contains little-endian Float16 luma in normalized nonlinear code values, with a 256×144 source and a 512×288 Metal target. The student trains on 000–019. It reports full-image NumPy RMSE and peak absolute error against 020–023 only after exporting weights. This measures agreement with a renderer. The teacher is not high-resolution ground truth.

For a shape-only timing trial, `Experiments/Packed/prepare.sh --steps 0` exports **untrained** weights using the same Python environment. Every invocation replaces the local weights and check fixture in `.build/packed`. Rerun the default preparation before assessing quality. Record the printed weight SHA-256 with the trial.

## Model

- A 2×2 source square becomes four row-major channels. Five 3×3 convolutions run at 960×540 for 1080p input. Extraction maps four channels to sixteen. Three nonlinear layers use a leaky ReLU of slope 1/8 with learned offsets and a skip from extraction. A linear projection predicts sixteen residuals in row order. The final shader adds each residual to its nearest source sample and writes a 4×4 output block.
- Each layer clamps to the edge of the packed grid. During training each extraction filter has zero mean. For half-precision inference each tap subtracts the same upper-left sample of the central square. This suppresses DC error from weight rounding. Subtracting the activation of each bias also preserves zero residuals on flat fields. No range conversion or clipping is applied.
- Five dispatches evaluate 9,792 weighted products per packed site, or **2,448 per source pixel**. This count excludes packing, additions outside convolutions, activations and composition. It cannot predict complete rendering time. Weights consist of 612 half4x4 matrices and 48 half biases, 19,680 bytes total.
- `Packed.encode` accepts even-sized R16Unorm, R8Unorm or R16Float textures. The output is a private, double-width and double-height R16Float texture for the ordinary video compositor. Use one queue in submission order and finish consuming each output before the next encode overwrites it. Only the check performs readback.

## Training and arithmetic checks

Seed 2448 fixes NumPy initialization and crop selection. MLX uses FP32 Adam with bias correction and a cosine decay from 0.002 to 0.00005 over 3,000 updates. A batch contains sixteen 52×52 source patches sampled at arbitrary integer offsets to expose both packing parities. Valid convolutions discard a five-site halo on every side. Loss on the remaining 64×64 target is the mean of squared error plus 0.04 times absolute error. Floating-point behavior can vary across MLX versions and devices.

The independent NumPy reference uses exported-precision coefficients with FP32 accumulation. The standalone Metal check compares all pixels of a 68×52 output including corners and partial threadgroups, requiring RMSE below 0.003 for each of the sixteen phases and maximum absolute error below 0.015 overall. It also requires exact reproduction of constant 0.75. These are implementation checks. A lower-cost student still needs end-to-end p95 measurements, held-out high-resolution comparisons and motion checks for alternate-frame shimmer, especially on one-pixel pans.
