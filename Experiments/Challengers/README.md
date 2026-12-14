# Compare three new reconstruction methods

The lab builds separately from the single playback renderer. Run from the project root after preparing the dependencies in [Testing](../../Docs/TESTING.md). The first preparation installs the [pinned learning packages](../Tutor/requirements.txt) into a disposable local environment and trains from synthetic images. Prepare once, retain the artifacts and hashes, and stop competing work before timing.

```sh
Experiments/Challengers/run.sh prepare
Experiments/Challengers/run.sh verify
Experiments/Challengers/run.sh truth
Experiments/Challengers/run.sh appearance
shasum -a 256 .build/{fixture,motion,reference}.hevc .build/packed/weights.f16 .build/directional/filters.f16
LUMADECK_BENCHMARK=1 Experiments/Challengers/run.sh bench motion >.build/motion-run.log 2>&1
python3 Experiments/Pipeline/summarize.py .build/motion-run.log
```

Repeat the last two commands separately for `fixture` and `reference`, with distinct output paths. Each benchmark uses one idle gate. A forward and reverse pass measures the dense baseline, playback, [directional filters](../Directional/README.md), [packed network](../Packed/README.md) and [motion-aware hybrid](../Hybrid/README.md). Each visit warms up on all 120 frames, then measures 360. Pool the 720 raw GPU times per method and compare the two separate visits. The GPU command includes chroma, color conversion and final offscreen rendering. The wait measurement includes decode, host work and blocking. Neither measures display delivery.

- `verify` checks the packed model against NumPy, checks hybrid reuse against its own recomputation, tests playback luma equality with dense and validates all three methods on 120 pictures per clip, including static HDR metadata.
- `appearance` compares the final RGB of each candidate to the dense model on all three clips. This measures renderer agreement.
- `truth` compares eight methods with 20 or 120 uncompressed [high-resolution originals](../Reference/README.md). It evaluates the active picture only in PQ steps (0–1023), pooling channel squared errors before taking roots. Negative linear values are counted and clamped to zero for PQ. Edge pixels have a horizontal or vertical neighbor differing by at least 32 codes in any reference channel. A highlight reaches 668 in at least one channel. HUD coordinates come from the scene. Changes between samples (100 ms by default or one source period at full cadence) exclude the cut. See [the comparison protocol](../Parity/README.md) for temporal error and its limits.
- Use [display trials](../Presentation/README.md) for actual presentation results. Keep the window visible, the content matched and the machine free. All named alternatives are lab-only.
