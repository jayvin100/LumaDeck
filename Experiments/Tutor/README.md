# Synthetic distillation pairs

Run `Experiments/Tutor/run.sh` at repository root. It uses a local virtual environment under `.build/learning` with pinned NumPy, MLX and MLX Metal versions. The environment, HEVC samples, neural outputs and trained research artifacts are ignored. No additional runtime dependencies enter the application. The system requirements of the ordinary lab apply, with Python 3.15 on the test Mac.

A fixed seed generates 24 low-resolution nonlinear luma crops containing soft gradients, circles, subpixel slopes, lines, procedural texture, fine lattices and HUD-like edges. FFmpeg and x265 encode 10-bit intra pictures with varied quantization. The trainer reads a 256×144 row-major Float16 source in each `.y` file. These values are rounded from the R16Unorm representation of MSB-aligned decoded samples. The separate dense 16-channel Metal renderer consumes the original aligned UInt16 input and emits the 512×288 Float16 `.x2` target. The [model notice](../../THIRD_PARTY_NOTICES.md) applies to the teacher. Out-of-range responses are retained until final composition.

Indices 000–019 are for training. Indices 020–023 are held out, at a different quantization and with independent seeds. They test generalization to new examples within the same generated families. The [reference scene](../Reference/README.md) and both 1080p regression clips never enter training. [Packed](../Packed/README.md) and [Directional](../Directional/README.md) share the split. The [hybrid](../Hybrid/README.md) uses the intact teacher directly.

This exercise reproduces a particular renderer on a small, synthetic corpus. It cannot establish visual parity with a client on actual games or supply evidence of the cost per displayed frame.
