# Directional 2× luma reconstruction

This offline experiment learns four subpixel filters from the dense 16-channel renderer. It never reads a previous frame or skips a source. Motion and stills use the same single Metal dispatch followed by the existing video compositor.

## Prepare from the repository root

The [synthetic tutor](../Tutor/) supplies `.build/tutor/000.y` through `023.y` and corresponding `.x2` files. Each pair contains row-major little-endian Float16 luma at 256×144 and 512×288. With those files already generated, the only trainer dependency is the Apple C++ toolchain.

```sh
Experiments/Directional/prepare.sh --self-test
Experiments/Directional/prepare.sh
shasum -a 256 .build/directional/filters.f16
```

The first command tests clamped boundaries, phase order, learning, table lookup, flat fields and translation on small CPU cases without tutor files. The second runs those tests, fits pictures 000–019, evaluates 020–023 and writes a 12,544-byte RGBA16Float table under `.build/directional/`. A missing, incorrectly sized or nonfinite input fails preparation. The Swift wrapper loads the table and shader relative to the repository root. Use one instance per serial queue and consume the returned private R16Float texture before encoding the next picture.

## How the filter works

Each thread reads a clamped 5×5 luma patch. In each of the four central 2×2 cells it computes the diagonal differences `a = SE − NW` and `b = NE − SW`. The local gradient tensor supplies a point in a 7×7 coefficient grid.

```text
direction = (2 Σab, Σa² − Σb²) / (Σa² + Σb² + 0.01)
grid = (3, 3) + 3 × direction
```

The angle is twice the edge normal angle. The radius falls with lower coherence or weaker gradients. Bilinear interpolation across adjacent nodes avoids a hard orientation switch. Each node uses 24 differences from the center and the eight absolute differences in the inner ring. Adding the predicted correction to the center preserves constants. Each feature occupies its own 7×7 tile, with channels ordered top left, top right, bottom left and bottom right.

The trainer fits all nodes jointly by least squares in Float64 with a ridge penalty of 0.5 on the difference from bilinear coefficients. Only neighboring nodes share a sample, so the normal matrix is banded. The shader accumulates interpolated half coefficients in Float32. Like the teacher, it keeps headroom outside 0–1 through reconstruction and leaves range expansion, chroma, clipping and PQ decoding to the compositor.

## CPU agreement with the dense teacher

Two local fits on the same synthetic inputs produced SHA-256 `a433551637516758a81136be513201f636570dab4fc719e4f8ab7d35b149e73d`. The CPU comparison rounds coefficients, interpolated weights and output to Float16. The bilinear baseline uses the same pixel centers and border rule.

| Held-out picture | Luma RMSE | Peak absolute error | Bilinear RMSE |
| --- | ---: | ---: | ---: |
| 020 | 0.0070679 | 0.1391602 | 0.0135204 |
| 021 | 0.0121905 | 0.1076660 | 0.0276297 |
| 022 | 0.0197529 | 0.1875000 | 0.0414438 |
| 023 | 0.0120525 | 0.2348633 | 0.0312839 |
| All 589,824 output samples | 0.0135462 | 0.2348633 | 0.0301765 |

The four phase RMSEs were 0.0135276, 0.0135907, 0.0134412 and 0.0136248. These are normalized luma errors against the teacher. Metal sampler precision can differ. A large individual error remains, and these still images cannot establish temporal stability, original detail, perceived HDR quality or rendering time. Check both full-resolution replays, including motion transitions, and evaluate fine moving geometry separately before drawing conclusions.
