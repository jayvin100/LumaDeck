"""Procedural-only low-resolution video crops, grouped by split and pattern.
No files outside this lab supply training content. Include half-pixel detail,
dark gradients, broad flat regions, specular shapes and varying compression.
"""
import subprocess
from pathlib import Path
import numpy as np

out = Path(".build/tutor")
width, height = 256, 144
y, x = np.mgrid[:height, :width].astype(np.float32)


def generate(index):
    rng = np.random.default_rng(7011 + index)
    def noise(block):
        return rng.normal(size=(height // block, width // block)).repeat(block, 0).repeat(block, 1)

    # A crop covers gradients and a number of small independent textures.
    level = rng.uniform(0.1, 0.62)
    base = level + rng.uniform(-0.20, 0.20) * (x / width - 0.5) + 0.05 * np.sin(x * 0.01 + y * 0.04)
    z = sum(noise(s) * 0.018 * s**0.5 for s in (1, 2, 4, 8, 16))
    if index % 4 == 0:
        c = base + z * 0.42
        for _ in range(128):
            cx, cy = rng.uniform(0, width), rng.uniform(0, height)
            distance = np.hypot(x - cx, y - cy) - rng.uniform(1.2, 24)
            opacity = np.clip(0.5 - distance / rng.uniform(0.4, 3.0), 0, 1)
            c = c * (1 - opacity) + rng.uniform(0.025, 0.88) * opacity
    elif index % 4 == 1:
        c = base + z * 0.1
        for j in range(0, height, 24):
            for i in range(0, width, 32):
                a = rng.uniform(0, np.pi)
                grid = (x[:24,:32]*np.sin(a) + y[:24,:32]*np.cos(a)) / rng.uniform(1, 9)
                weave = (x[:24,:32]*np.cos(a) - y[:24,:32]*np.sin(a)) / rng.uniform(1, 9)
                w = np.sin(grid * np.pi + rng.uniform(0, 2))
                if rng.random() < 0.6:
                    w *= np.cos(weave * np.pi)
                c[j:j+24,i:i+32] += rng.uniform(.03,.4) * np.tanh(w * rng.uniform(1, 15))
    elif index % 4 == 2:
        c = base * 0.56 + 1.1 * z
        for _ in range(60):
            a = rng.uniform(0, np.pi)
            d = (x - rng.uniform(0,width)) * np.cos(a) + (y - rng.uniform(0,height)) * np.sin(a)
            c += rng.uniform(-.18,.45) * np.exp(-d*d / rng.uniform(.15,2))
    else:
        c = base * .67 + .06*z
        for i in range(200):
            left, top = rng.integers(width), rng.integers(height)
            w, h = rng.integers(1, 28), rng.integers(1, 15)
            c[top:top+h, left:left+w] = rng.uniform(.005, .85)
        c[0:16,:] = np.linspace(0,0.32,width)
    # Apply short separable blur to some crops. Keep endpoints intact.
    if index % 3 == 0:
        for axis in (0,1):
            c = 0.66*c + 0.17*(np.roll(c,1,axis)+np.roll(c,-1,axis))
    return np.rint(np.clip(c,0,1)*876+64).astype('<u2')


def main():
    raw = [generate(i) for i in range(24)]
    neutral = np.full((height//2, width),512, dtype='<u2').tobytes()
    # Encode each intra picture separately by prediction dependency, so no
    # held-out source can affect another picture through motion prediction.
    params = "keyint=1:bframes=0:pools=none:frame-threads=1:wpp=0:rc-lookahead=0:info=0:log-level=error"
    for offset, qp in [(0,19), (8,28), (16,23), (20,25)]:
        n = 8 if offset < 16 else 4
        stream = subprocess.run(["ffmpeg", "-nostdin", "-v", "error", "-f", "rawvideo", "-pix_fmt",
            "yuv420p10le", "-s", f"{width}x{height}", "-i", "-", "-c:v", "libx265", "-preset",
            "ultrafast", "-qp", str(qp), "-x265-params", params, "-f", "hevc", "-"],
            input=b"".join(f.tobytes()+neutral for f in raw[offset:offset+n]), capture_output=False,
            stdout=subprocess.PIPE, check=True).stdout
        decoded = subprocess.check_output(["ffmpeg","-nostdin","-v","error","-f","hevc","-i","-",
            "-pix_fmt","yuv420p10le","-f","rawvideo","-"], input=stream)
        images = np.frombuffer(decoded, '<u2').reshape(n, height * 3 // 2, width)
        for j, a in enumerate(images):
            code = a[:height]
            if code.max() > 1023:
                raise RuntimeError("Expected ten-bit samples")
            y16 = code << 6
            slug = out / f"{offset+j:03d}"
            y16.tofile(slug.with_suffix(".p010"))
            (y16.astype(np.float32)/65535).astype('<f2').tofile(slug.with_suffix(".y"))


if __name__ == "__main__":
    main()
