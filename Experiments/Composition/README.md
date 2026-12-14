# Final-pass HDR reconstruction

Keep all 16 neural channels and vary only the last sampling step. The experiment replaces the two sampling expressions in a private copy of the app shader. The color matrix, transfer, range and left chroma phase come from the existing decoder and compositor.

- **luma** reduces the 3840×2160 reconstruction to 3024×1701 with a separable, scale-adjusted Lanczos-2 kernel. Each axis repeats after 63 phases. A 6×6 footprint covers its support. Limit the result to the four central texels.
- **chroma** uses the [clamped Catmull-Rom sampler](../Pipeline/Cubic.metal) on both chroma channels.
- **both** combines these filters.
- **guided** uses four neighboring chroma samples. Weight each bilinear coefficient by the reciprocal of one plus the squared luma difference scaled by ten. The luma lookup undoes the chroma offset. Use the app luma filter for final output.

Generate [the full-cadence reference](../Reference/README.md) before scoring. The luma table is specific to this one geometry. Stage after every change to the runner, shader or generator.

```sh
Experiments/Pipeline/run.sh build
python3 -B Experiments/Composition/stage.py
for arm in offscreen composition/chroma composition/luma composition/both composition/guided; do
    ".build/$arm/measure" Playback .build/reference.hevc truth
done
```

The high-resolution reference is synthetic. The comparison includes encoder loss, decoding, neural reconstruction and final color. Temporal residuals use consecutive frames in each shot. They cannot establish subjective smoothness or blind preference. See [results](../../Docs/BENCHMARKS.md#build-11--offline-comparisons).
