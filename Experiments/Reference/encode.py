"""Feed the rendered low-resolution input to x265 and verify the pair before publication."""
import hashlib
import json
import os
from pathlib import Path
import struct
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path("Scripts").resolve()))
from fixture import COUNT, HEIGHT, WIDTH, pq, verify

ROOT = Path(".build")
INTERVAL = 1 if os.environ.get("LUMADECK_FULL_REFERENCE") == "1" else 6
FRAMES = range(0, COUNT, INTERVAL)
SIZE = 3024 * 1701 * 3 * 2


def encode(work):
    rate = os.environ.get("LUMADECK_REFERENCE_RATE", "40M")
    if rate not in ("40M", "20M", "12M", "10M"):
        raise ValueError("Expected a 40M, 20M, 12M or 10M reference")
    # Keep the low-delay GOP, colorimetry, HDR metadata and AUDs of Scripts/fixture.py.
    params = ("pools=none:frame-threads=1:wpp=0:bframes=0:aud=1:repeat-headers=1:info=0:"
              "open-gop=0:keyint=60:scenecut=0:rc-lookahead=0:log-level=error:"
              "colorprim=bt2020:transfer=smpte2084:colormatrix=bt2020nc:range=limited:"
              "chromaloc=0:master-display=G(8500,39850)B(6550,2300)R(35400,14600)"
              "WP(15635,16450)L(10000000,1):max-cll=1000,400")
    clip = work / "reference.hevc"
    args = ["ffmpeg", "-nostdin", "-v", "error", "-f", "rawvideo",
            "-pixel_format", "yuv420p10le", "-video_size", f"{WIDTH}x{HEIGHT}",
            "-framerate", "60", "-i", "pipe:0", "-c:v", "libx265", "-profile:v", "main10",
            "-preset", "ultrafast", "-b:v", rate, "-x265-params", params, "-f", "hevc", str(clip)]
    with subprocess.Popen(args, stdin=subprocess.PIPE) as encoder:
        subprocess.run([ROOT / "reference-work/scene", work, str(COUNT), str(INTERVAL)],
                       stdout=encoder.stdin, check=True)
        encoder.stdin.close()
        if encoder.wait():
            raise RuntimeError("Reference encoding failed")
    clip_digest = verify(clip)
    digest = hashlib.sha256()
    files = [work / f"{i:03d}.rgb" for i in FRAMES]
    for frame in files:
        data = frame.read_bytes()
        if len(data) != SIZE:
            raise ValueError(f"Unexpected byte count for {frame.name}")
        # Every component is an unsigned little-endian word in [0, 1023].
        if max(data[1::2]) > 3:
            raise ValueError(f"Out-of-range PQ sample in {frame.name}")
        # Known static patches also catch swapped channels, row stride or letterboxing.
        for x, y, rgb in [(69, 115, (0.009, 0.016, 0.034)), (79, 81, (203,) * 3),
                          (82, 129, (17, 276, 194))]:
            actual = struct.unpack_from("<3H", data, (y * 3024 + x) * 6)
            if any(abs(code - round(pq(nits) * 1023)) > 1 for code, nits in zip(actual, rgb)):
                raise ValueError(f"Bad HUD patch in {frame.name} at {(x, y)}")
        digest.update(data)

    destination = ROOT / "reference"
    destination.mkdir(exist_ok=True)
    # A mixed generation after a crash must never look like a valid pair.
    manifest = work / "pair.json"
    manifest.write_text(json.dumps({"clip": clip_digest, "rgb": digest.hexdigest(), "interval": INTERVAL}) + "\n")
    for frame in files:
        frame.replace(destination / frame.name)
    print(f"Verified {COUNT} frames, {clip.stat().st_size * 8 * 60 / COUNT / 1e6:.3f} Mbps, "
          f"HEVC SHA-256 {clip_digest}")
    clip.replace(ROOT / clip.name)
    manifest.replace(destination / manifest.name)
    print(f"Verified {len(files)} RGB references, concatenated SHA-256 {digest.hexdigest()}")


if __name__ == "__main__":
    with tempfile.TemporaryDirectory(dir=ROOT) as tmp:
        encode(Path(tmp))
