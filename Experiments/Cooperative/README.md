# Cooperative FSRCNNX-16 mapping

This offline experiment changes how the four 3×3 mapping passes fetch their
input. Each 16×8 group fills a shared 18×10 tile, including a one-pixel
halo. Four half4 slices occupy 5,760 bytes. At full tile size each mapping
pass issues 720 texture samples per group, down from 4,608. Texture caching,
shared memory reads, synchronization and arithmetic all affect elapsed time.

The [generator](generate.py) uses the [pinned translator](../Neural/generate.py).
It retains the sampler, weights, operation order, precision, residual branch,
extraction, reconstruction and host dispatch layout. Short edge groups divide
the same 180 positions among the participating lanes. The dense path reaches
one barrier before consuming the tile. The selective path keeps the production
shader so the Pipeline harness can compare the candidate to an independent
implementation.

## Reproduce

Run from the repository root. The CPU check verifies tap order and coefficients
and simulates border addressing across all 128 possible group sizes.

```sh
python3 -B Experiments/Cooperative/check.py
Experiments/Pipeline/run.sh build
test -s .build/motion.hevc || python3 Scripts/fixture.py .build/motion.hevc --motion
Experiments/Cooperative/stage.sh
```

The last step copies the current runner and resources into an ignored lab
directory. It never writes to the app or the baseline bundle. Re-stage after
changing the runner or generator.

```sh
set -e
for clip in fixture motion; do
    .build/offscreen/measure Playback ".build/$clip.hevc" exact
    .build/cooperative/measure Playback ".build/$clip.hevc" exact
    .build/cooperative/measure Advanced ".build/$clip.hevc" accuracy
done
```

The two exact checks compare each of the 120 decoded pictures first between
production selective and production dense, then between production selective
and cooperative dense. The accuracy check measures the candidate against the
existing FP32 arithmetic reference with FP16 maps. If the [reference
clip](../Reference/README.md) is available, include it in the loop and run
`.build/cooperative/measure Advanced .build/reference.hevc truth`.

For timing, keep competing work stopped and follow the [idle
protocol](../../Docs/BENCHMARKS.md). Each bundle uses the lab name `Advanced` for
dense reconstruction. Distinguish the two arms by the directory in the
trial label. Each visit warms up on 120 pictures and measures 360. Keep raw
samples by clip and arm and inspect each visit before pooling. Include GPU
p95 and p99 as well as arrival to host wait return. This offscreen measurement
cannot establish display latency or smoothness.

```sh
LUMADECK_BENCHMARK=1 Scripts/idle-gate.swift -- /bin/bash -ec '
    for clip in fixture motion; do
        for arm in offscreen cooperative cooperative offscreen; do
            echo "trial $clip $arm"
            ".build/$arm/measure" Advanced ".build/$clip.hevc" bench
        done
    done' > .build/cooperative/paired.log 2>&1
```

## Provenance

FSRCNNX x2 16-0-4-1, © 2017–2021 igv, LGPL-3.0-or-later. The 2026-12-13
cooperative Metal adaptation retains the original notice and pin check. See
the [GLSL model](../Neural/Models/FSRCNNX_x2_16-0-4-1.glsl), the
[license texts](../../Sources/LumaDeck/Resources/Neural/) and the
[project inventory](../../THIRD_PARTY_NOTICES.md#neural-upscaling).

## Selective dispatch

The staging script also builds a frozen original control and a second experiment with the assignments reversed. The mask is uniform per 16×8 group. All active lanes load the tile and cross the barrier together. Compare the masked tiled path directly with the original dense shader before measuring the two masked implementations.

```sh
for clip in fixture motion reference; do
    .build/cooperative-selective/measure Playback ".build/$clip.hevc" exact
done
LUMADECK_BENCHMARK=1 Experiments/Cooperative/paired.sh selective >.build/selective.log 2>&1
python3 Experiments/Pipeline/summarize.py .build/selective.log
```

Use `paired.sh dense` to compare the dense implementations. The script uses two visits per implementation on each clip. Keep the 16-channel model, output generation and command ordering fixed. Compare the first moving image after still content as well as the pooled p95 and p99.
