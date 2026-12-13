# Full-width 16-channel strip experiment

Each of the three internal feature arrays for a full decoded P010 picture needs 1920×1080×16×2 bytes. The experiment keeps the full decoded plane and reconstructed output on the GPU and allocates three 1920×74 arrays with identical channel depth. Nominal feature storage falls from 189.84 MiB to 13.01 MiB before alignment and texture allocation overhead. This is an allocation calculation. It does not measure cache residency, bandwidth or energy.

Each strip reconstructs at most 64 source rows. Four 3×3 mapping passes and the final 3×3 reconstruction require a halo of five rows on each side. Extraction samples the original full-height source at global coordinates. At physical image edges the 74-row slab stays aligned with the first or last image row, preserving clamp-to-edge behavior. Each output row is written once. The last slab reconstructs 56 rows. Buffers are overwritten on the same tracked serial encoder after each reconstruction.

This layout encodes 102 dispatches per picture. The first five layers process 1,258 rows instead of 1,080. The reduced storage must offset the extra work to improve timing. The [translator](../Neural/generate.py) uses the pinned GLSL weights and preserves all six kernels. The lab changes only input and output addressing.

```sh
Experiments/Pipeline/run.sh build
for clip in fixture motion reference; do
    .build/offscreen/measure Strips ".build/$clip.hevc" exact
done
LUMADECK_BENCHMARK=1 Experiments/Strips/paired.sh >.build/strips.log 2>&1
python3 Experiments/Pipeline/summarize.py .build/strips.log
```

The exact check reads back each 3840×2160 luma result and compares every bit with direct dense reconstruction. Run the timed trial separately after all correctness checks. Only the standalone pipeline includes this experiment. See [licensing](../../THIRD_PARTY_NOTICES.md#neural-upscaling).
