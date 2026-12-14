"""CPU-only, synthetic Main10 encoding error and ideal FIFO transmission experiment."""
import json
import math
from pathlib import Path
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "Scripts"))
from fixture import COUNT, WIDTH, HEIGHT, pattern, encode, verify


def fifo(sizes, mbps):
    """Each whole picture becomes available on an exact 60 Hz clock."""
    if not sizes or mbps <= 0 or min(sizes) <= 0:
        raise ValueError("Need positive sizes and capacity")
    # One period is 'capacity' ticks. Each bit takes 60 ticks. Avoid roundoff
    # when testing intervals right at 25 ms (one and a half periods).
    capacity = mbps * 1_000_000
    delays, waits = [], []
    for size in sizes:
        waits.append(max(0, delays[-1] - capacity) if delays else 0)
        delays.append(waits[-1] + 8 * size * 60)
    def ms(ticks):
        return round(ticks * 1000 / (60 * capacity), 3)
    return dict(capacityMbps=mbps, delayP95MS=ms(sorted(delays)[math.ceil(len(delays)*.95)-1]),
                maxQueueMS=ms(max(waits)), maxDelayMS=ms(max(delays)),
                gapsOver25MS=sum(2*(b-a) > capacity for a, b in zip(delays, delays[1:])))


def packet_sizes(clip):
    records = json.loads(subprocess.check_output([
        "ffprobe", "-v", "error", "-show_packets", "-show_entries", "packet=size,flags",
        "-of", "json", str(clip)]))["packets"]
    sizes = [int(p["size"]) for p in records]
    if (len(sizes) != COUNT or sum(sizes) != clip.stat().st_size
            or [i for i, p in enumerate(records) if "K" in p["flags"]] != [0, 60]):
        raise ValueError("Unexpected picture boundaries or incomplete stream")
    return sizes


def luma_rmse(clip, motion, work):
    # Recreate the exact original samples on stdin. Compute error on the
    # decoded 10-bit video-range Y plane, before any display reconstruction.
    stats = work / "errors.txt"
    args = ["ffmpeg", "-nostdin", "-v", "error", "-threads", "1", "-i", str(clip),
            "-f", "rawvideo", "-pixel_format", "yuv420p10le", "-video_size", f"{WIDTH}x{HEIGHT}",
            "-framerate", "60", "-i", "pipe:0", "-filter_complex_threads", "1",
            "-filter_complex", f"[0:v]settb=1/60,setpts=N[a];[1:v]settb=1/60,setpts=N[b];"
                               f"[a][b]psnr=stats_file={stats}:shortest=1", "-f", "null", "-"]
    with subprocess.Popen(args, stdin=subprocess.PIPE) as process:
        for block in pattern(motion):
            process.stdin.write(block)
        process.stdin.close()
        if process.wait():
            raise RuntimeError("Luma comparison failed")
    rows = [dict(field.split(":", 1) for field in line.split()) for line in stats.read_text().splitlines()]
    if [int(r["n"]) for r in rows] != list(range(1, COUNT + 1)):
        raise ValueError("Incomplete comparison")
    return round(math.sqrt(sum(float(r["mse_y"]) for r in rows) / COUNT), 3)


def trial(work, motion, target):
    clip = work / "sample.hevc"
    encode(clip, motion, mbps=target)
    digest = verify(clip)
    sizes = packet_sizes(clip)
    return dict(pattern="scroll" if motion else "mixed", targetMbps=target, sha256=digest,
                actualMbps=round(sum(sizes)*8*60/COUNT/1e6, 3), peakBytes=max(sizes),
                lumaRMSE=luma_rmse(clip, motion, work),
                fifo=[fifo(sizes, rate) for rate in (15, 25, 40)])


if __name__ == "__main__":
    Path(".build").mkdir(exist_ok=True)
    for moving in (False, True):
        for requested in (12, 20, 40):
            with tempfile.TemporaryDirectory(dir=".build") as folder:
                print(json.dumps(trial(Path(folder), moving, requested)), flush=True)
