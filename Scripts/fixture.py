"""Generate a local synthetic HDR10 elementary stream. No recording is needed."""
import argparse
import array
import hashlib
import json
import pathlib
import re
import subprocess
import sys
import tempfile

WIDTH, HEIGHT, COUNT = 1920, 1080, 120
# Repeat-30 clip: the luma rows a refinement picture lifts by LIFT codes, and
# the quantizer that puts both picture classes near the sizes seen in a live
# 30-in-60 stream (new pictures 8 to 48 kB, refinements 1 to 4 kB).
REFINED_ROWS, LIFT, REPEAT_QP = range(480, 600), 24, 44


def pq(nits):
    """ST 2084 nonlinearity, absolute cd/m² to unit code."""
    y = (nits / 10000) ** (2610 / 16384)
    return ((3424 / 4096 + 2413 / 128 * y) / (1 + 2392 / 128 * y)) ** (2523 / 32)


def yuv(r, g, b):
    r, g, b = map(pq, (r, g, b))
    y = 0.2627 * r + 0.6780 * g + 0.0593 * b
    return (round(64 + 876 * y),
            round(512 + 448 * (b - y) / (1 - 0.0593)),
            round(512 + 448 * (r - y) / (1 - 0.2627)))


def words(values):
    data = array.array("H", values)
    if sys.byteorder != "little":
        data.byteswap()
    return data.tobytes()


def pattern(motion=False, repeat=False):
    # The top row exercises near-black steps, diffuse white and specular highlights.
    levels = [0, .001, .005, .01, .05, .1, .5, 1, 2, 5, 10, 50, 100, 203, 400, 1000]
    steps = words(yuv(n, n, n)[0] for n in levels for _ in range(WIDTH // len(levels)))
    ramp = words(round(64 + 876 * pq(1000) * x / (WIDTH - 1)) for x in range(WIDTH))
    # BT.2020 bars with edges aligned on both luma and chroma planes.
    bars = [yuv(*rgb) for rgb in [(100, 100, 100), (100, 100, 0), (0, 100, 100),
                                   (0, 100, 0), (100, 0, 100), (100, 0, 0),
                                   (0, 0, 100), (0, 0, 0)]]
    planes = []
    for channel in range(3):
        width = WIDTH if channel == 0 else WIDTH // 2
        row = words(color[channel] for color in bars for _ in range(width // len(bars)))
        planes.append(row * (240 if channel == 0 else 120))

    neutral = words([512]) * ((HEIGHT - 240) * WIDTH // 4)
    background = words([yuv(.2, .2, .2)[0]]) * WIDTH
    light = yuv(400, 400, 400)[0]
    # Moving slanted edges, alternating 1/2/4/8/16-pixel features and a thin white reticle.
    def stripes(lift):
        return [words((light if ((x + i) // pitch + i // pitch) % 2 else 104) + lift
                      for pitch in (1, 2, 4, 8, 16) for x in range(WIDTH // 5))
                for i in range(32)]
    detail = stripes(0)
    highlight = words([yuv(1000, 1000, 1000)[0]])
    cursor = highlight * 2 + words([64]) * 28 + highlight * 2
    lifted = stripes(LIFT) if repeat else None
    for i in range(COUNT):
        if repeat:
            # Thirty new pictures a second in a 60 Hz stream. Each even picture
            # is a full-field scroll step. The odd picture after it repeats it
            # with a band of luma lifted, so most tiles match and some do not.
            step = i // 2
            rows = []
            for band in range(9):
                shift = 2 * ((13 + band * 2) * (step if band % 2 else -step) % WIDTH)
                for j in range(120):
                    source = lifted if i % 2 and 120 * band + j in REFINED_ROWS else detail
                    row = source[(j % 24 + 3 * step + 7 * band) % 32]
                    rows.append(row[shift:] + row[:shift])
            yield b"".join(rows)
            yield words([496 + step % 32]) * (WIDTH * HEIGHT // 4)
            yield words([528 - step % 32]) * (WIDTH * HEIGHT // 4)
            continue
        if motion:
            # Full-field scroll. Move all regions every source tick, reverse
            # direction across bands and change chroma across the whole image.
            # Deliberately hostile to exact tile reuse.
            for band in range(9):
                shift = 2 * ((13 + band * 2) * (i if band % 2 else -i) % WIDTH)
                block = [detail[(j + 3 * i + 7 * band) % 32] for j in range(24)]
                yield b''.join(row[shift:] + row[:shift] for row in block) * 5
            yield words([496 + i % 32]) * (WIDTH * HEIGHT // 4)
            yield words([528 - i % 32]) * (WIDTH * HEIGHT // 4)
            continue
        # 60 Hz motion, then paired source frames, then a still. Lossy encoding
        # means these repeats alone do not prove decoded pixel equality.
        t = i if i < 60 else min(104, i & ~1)
        yield steps * 120 + ramp * 120 + planes[0]
        offset = 2 * (t * 7 % WIDTH)
        lines = [row[offset:] + row[:offset] for row in detail]
        yield b"".join(lines * 12)
        x = 2 * (t * 17 % (WIDTH - 96))
        track = background[:x] + cursor + background[x + len(cursor):]
        cross = background[:x] + highlight * 96 + background[x + 192:]
        yield track * 106 + cross * 4 + track * 106
        for plane in planes[1:]:
            yield neutral[:120 * WIDTH] + plane + neutral[120 * WIDTH:]


def encode(path, motion=False, *, mbps=None, repeat=False):
    params = ("pools=none:frame-threads=1:wpp=0:bframes=0:aud=1:repeat-headers=1:info=0:"
              "open-gop=0:keyint=60:scenecut=0:rc-lookahead=0:log-level=error:"
              "colorprim=bt2020:transfer=smpte2084:colormatrix=bt2020nc:range=limited:"
              "chromaloc=0:master-display=G(8500,39850)B(6550,2300)R(35400,14600)"
              "WP(15635,16450)L(10000000,1):max-cll=1000,400")
    control = ["-qp", str(REPEAT_QP if repeat else 16)] if mbps is None else ["-b:v", f"{mbps}M"]
    args = ["ffmpeg", "-nostdin", "-v", "error", "-f", "rawvideo",
            "-pixel_format", "yuv420p10le", "-video_size", f"{WIDTH}x{HEIGHT}",
            "-framerate", "60", "-i", "pipe:0", "-c:v", "libx265", "-profile:v", "main10",
            "-preset", "ultrafast", *control, "-x265-params", params, "-f", "hevc", str(path)]
    with subprocess.Popen(args, stdin=subprocess.PIPE) as process:
        for block in pattern(motion, repeat):
            process.stdin.write(block)
        process.stdin.close()
        if process.wait() != 0:
            raise RuntimeError("Fixture encoding failed")


def verify(path):
    probe = subprocess.check_output(["ffprobe", "-v", "error", "-count_frames",
                                     "-show_streams", "-of", "json", str(path)])
    stream, = json.loads(probe)["streams"]
    wanted = dict(codec_name="hevc", profile="Main 10", pix_fmt="yuv420p10le",
                  width=WIDTH, height=HEIGHT, color_range="tv", color_space="bt2020nc",
                  color_transfer="smpte2084", color_primaries="bt2020", r_frame_rate="60/1",
                  has_b_frames=0, nb_read_frames=str(COUNT))
    for key, value in wanted.items():
        if stream.get(key) != value:
            raise ValueError(f"Expected {key}={value}, got {stream.get(key)}")
    first = json.loads(subprocess.check_output([
        "ffprobe", "-v", "error", "-read_intervals", "%+#1", "-show_frames",
        "-of", "json", str(path)]))["frames"][0]
    side_data = {item["side_data_type"]: item for item in first.get("side_data_list", [])}
    if (side_data.get("Mastering display metadata", {}).get("max_luminance") != "10000000/10000"
            or side_data.get("Content light level metadata", {}).get("max_content") != 1000):
        raise ValueError("HDR10 mastering or content-light metadata is missing")
    data = path.read_bytes()
    if len(re.findall(rb"\x00\x00\x01\x46\x01", data)) != COUNT:
        raise ValueError("Missing HEVC access unit delimiters")
    return hashlib.sha256(data).hexdigest()


def sizes(path):
    """Encoded bytes of each access unit, split as the replay reader splits them."""
    data = path.read_bytes()
    starts = [m.start() - (m.start() > 0 and data[m.start() - 1] == 0)
              for m in re.finditer(rb"\x00\x00\x01\x46\x01", data)] + [len(data)]
    return [b - a for a, b in zip(starts, starts[1:])]


def verify_repeat(path):
    """Every refinement must be at most half of both neighbours. Keyframes are reported apart."""
    size = sizes(path)
    if len(size) != COUNT:
        raise ValueError("Unexpected access unit count")
    for i in range(1, COUNT, 2):
        if 2 * size[i] > min(size[i - 1], size[(i + 1) % COUNT]):
            raise ValueError(f"Picture {i} is not a small refinement ({size[i - 1]}, {size[i]}, {size[(i + 1) % COUNT]} bytes)")
    new = sorted(size[i] for i in range(2, COUNT, 2) if i % 60)
    refined = sorted(size[1::2])
    return (f"New pictures {new[0]} to {new[-1]} bytes, median {new[len(new) // 2]}. "
            f"Refinements {refined[0]} to {refined[-1]}, median {refined[len(refined) // 2]}. "
            f"Keyframes {size[0]} and {size[60]}.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("destination", type=pathlib.Path)
    kind = parser.add_mutually_exclusive_group()
    kind.add_argument("--motion", action="store_true", help="full-field scroll, every tile changes on every picture")
    kind.add_argument("--repeat30", action="store_true",
                      help="each scroll step followed by a near-identical refinement, as a 30-in-60 stream")
    args = parser.parse_args()
    destination = args.destination.absolute()
    destination.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=destination.parent) as tmp:
        generated = pathlib.Path(tmp) / "test.hevc"
        encode(generated, args.motion, repeat=args.repeat30)
        digest = verify(generated)
        note = verify_repeat(generated) if args.repeat30 else ""
        generated.replace(destination)
    print(f"Verified {COUNT} frames of 1080p60 Main 10 PQ. SHA-256 {digest}  {destination}")
    if note:
        print(note)
