# Motion-aware hybrid luma experiment

This standalone renderer tests the [Opus proposal](../../Docs/COUNCIL.md). Run from
the repository root. The application and its resources are unchanged.

```sh
Experiments/Hybrid/prepare.sh
Experiments/Hybrid/check.sh
```

Preparation regenerates the pinned 16-channel FSRCNNX source, copies its notices
to `.build/hybrid`, and needs no GPU. The runner reads the policy directly from
`Experiments/Hybrid/Hybrid.metal` at startup. The check
also prepares those resources and runs a small offscreen Metal comparison.
For the pipeline, compile `Experiments/Hybrid/*.swift` with the runner and call
`Hybrid(device:)` once per sequence. Encode, composite and commit in order on
one queue. A failed, uncommitted or still-running predecessor, a size change, or
a format change restarts at full neural quality. The output is a private 2×
R16Float luma texture in the original code domain. Always composite with the
current chroma and metadata, even on a luma repeat.

## Policy

- Compare full-precision normalized luma in 16×8 tiles. Every changed sample
  invalidates its neighborhood, including changes below the motion thresholds.
  Identical pictures keep the last result and freeze any ongoing fade. A held
  frame after a pan can therefore remain partly or fully cubic until luma changes.
- Enter fast motion above 0.045 mean absolute change when over 30% of samples
  change by more than 0.02. Exit below 0.018 mean change or 12% coverage.
  Preserve the decision between these limits. Favor neural detail when a
  one-pixel horizontal or vertical shift explains at least 80% of the difference,
  or when at least three high-contrast pairs stay stable. This last test aims to
  protect HUD strokes. It can miss moving or translucent text and misidentify
  periodic patterns. These thresholds are initial hypotheses.
- Advance the blend by one quarter on each distinct luma frame. Feather two
  source pixels on each side of tile boundaries. Both reconstructions use the
  current input. The cheap path computes four Catmull–Rom phases from 25 taps
  and limits each to the four surrounding input samples before blending.
- Expand changes of input or weight by one tile to cover the model's seven
  source pixels of reach and the feather. Request neural output wherever a
  nonzero weight can contribute. Expand those requests by another tile for
  the five upstream intermediate pixels. Only the resolved texture is reusable.

The check compares all luma bits against the same policy with both paths
recomputed everywhere on 14 synthetic 233×91 pictures. It checks motion and HUD
weights, frozen repeats, partial edge tiles and mutations next to tile seams.
The shared classifier and reconstruction math still need independent quality
evaluation. No timing or visual equivalence follows from the comparison.

## Credit

FSRCNNX x2 16-0-4-1 © 2017–2021 igv, LGPL-3.0-or-later. The unchanged
[translator](../Neural/generate.py) checks the original GLSL digest. This
2026-12-13 experiment supplies a new work mask and blends reconstructed luma.
See the [notice and GNU license texts](../../Sources/LumaDeck/Resources/Neural/)
and [third-party credits](../../THIRD_PARTY_NOTICES.md).
