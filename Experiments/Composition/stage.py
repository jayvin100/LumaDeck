#!/usr/bin/env python3
"""Stage private final-pass shaders. Reconstruction is identical across all arms."""
import math
from pathlib import Path
import shutil

ROOT = Path(__file__).resolve().parents[2]
SRC = ROOT / ".build/offscreen"
LAB = ROOT / ".build/composition"


def sinc(x):
    return 1 if x == 0 else math.sin(math.pi * x) / (math.pi * x)


def weights(t):
    # The reference viewport is 63/80 of reconstructed luma in both axes.
    x = [(i - t) * (63 / 80) for i in range(-2, 4)]
    w = [sinc(d) * sinc(d / 2) if abs(d) < 2 else 0 for d in x]
    return [v / sum(w) for v in w]


def table():
    # 80/63 maps successive destination centers to odd multiples of 1/126
    # relative to the nearest lower texel center. Test coverage at both edges.
    rows = [weights((k + .5) / 63) for k in range(63)]
    for i in range(3024):
        p = (i + .5) * 80 / 63 - .5
        k = int((p % 1) * 63)
        assert max(abs(a-b) for a, b in zip(rows[k], weights(p % 1))) < 1e-10
        assert abs(sum(rows[k]) - 1) < 1e-12
    data = ["{" + ", ".join(f"{w:.10f}f" for w in row) + "}" for row in rows]
    return "constant float taps[63][6] = {\n" + ",\n".join(data) + "\n};\n"


def stage():
    shader = (SRC / "Video.metal").read_text()
    cubic = (SRC / "Cubic.metal").read_text().split("fragment half4 cubicFragment")[0]
    code = table() + Path(__file__).with_name("Composition.metal").read_text()
    y, c = "luma.sample(linear, in.uv).r", "chroma.sample(linear, in.uv + u.sampling.xy).rg"
    filtered = "reduceLuma(luma, in.uv)"
    sharp = "cubicSample(chroma, in.uv + u.sampling.xy)"
    guided = "guideChroma(luma, chroma, in.uv, u.sampling.xy)"
    assert all(shader.count(k) == 1 for k in (y, c, "fragment half4 videoFragment"))
    for name, luma, chroma in (("luma", filtered, c), ("chroma", y, sharp),
                               ("both", filtered, sharp), ("guided", y, guided)):
        dst = LAB / name
        dst.mkdir(parents=True, exist_ok=True)
        shutil.copy2(SRC / "measure", dst)
        shutil.copytree(SRC / "Neural", dst / "Neural", dirs_exist_ok=True)
        result = shader.replace(y, luma).replace(c, chroma)
        result = result.replace("fragment half4 videoFragment", cubic + code + "\nfragment half4 videoFragment")
        (dst / "Video.metal").write_text(result)


if __name__ == "__main__":
    stage()
