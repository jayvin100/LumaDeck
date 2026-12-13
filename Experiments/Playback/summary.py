"""Read one automatic session locally. Emit only aggregate counters."""
import json
import math
from pathlib import Path
import re
import sys


def sections(folder):
    if folder.is_symlink():
        raise ValueError("Expected an archive directory")
    files = sorted(p for p in folder.iterdir() if re.fullmatch(r"[0-9]{6}\.json", p.name))
    if not files:
        raise ValueError("No automatic sections")
    for i, path in enumerate(files, 1):
        if (path.name != f"{i:06d}.json" or path.is_symlink() or not path.is_file()
                or path.stat().st_size > 256 * 1024):
            raise ValueError("Missing section or unexpected file")
        yield json.loads(path.read_bytes())


def ratio(a, b):
    return round(a / b, 4) if b else None


def summarize(rows):
    rows = list(rows)
    if not rows or any(r["live"] is not True or r["build"] != "11" for r in rows):
        raise ValueError("Expected Build 11 live sections")
    counts = [r["video"]["counts"] for r in rows]
    received = sum(c["received"] for c in counts)
    shown = sum(c["presented"] for c in counts)
    timely = sum(c["within25ms"] for c in counts)
    if not all(0 <= c["within25ms"] <= c["presented"] <= c["received"] for c in counts):
        raise ValueError("Invalid delivery counts")
    # Include partial and unsettled sections. Excluding them could hide outages.
    totals = {key: sum(r[key] for r in rows) for key in (
        "audioGaps", "audioDrops", "audioRejectedFrames", "audioPaddingFrames", "audioClockJumps",
        "audioArrivalGapsOver25ms", "opusConcealments", "opusDecoderMisses", "overlappingAVPauses",
        "acceptedAudioFrames", "renderedAudioFrames", "videoFECFailures", "lost", "hiddenTicks")}
    totals.update({key: sum(r["receiveWork"][key] for r in rows)
                   for key in ("admissionWaits", "overOneFrame", "audioGapsHalfOccupied")})
    totals.update({key: sum(c[key] for c in counts) for key in (
        "replaced", "cancelled", "skipped", "failed", "rejected", "inputGapsOver25ms",
        "regularInputPairs", "displayGapsWithRegularInput", "adjacentBothGaps")})
    intervals = [r["video"]["presentationIntervalMS"] for r in rows]
    n = sum(d["count"] for d in intervals)
    # Pool actual interval samples, including any measured across section
    # boundaries. Never average section percentiles or synthesize a gap.
    squares = sum(d["count"] * (d["variance"] + (d["mean"] - 1000/60)**2)
                  for d in intervals if d["count"])
    return dict(totals, sections=len(rows), unsettled=sum(not r["settled"] for r in rows),
                videoSeconds=round(sum(r["videoSeconds"] for r in rows), 3),
                received=received, presented=shown, within25ms=timely,
                presentedPerReceived=ratio(shown, received), within25msPerReceived=ratio(timely, received),
                intervalSamples=n, intervalRMS60MS=round(math.sqrt(squares/n), 3) if n else None,
                postGPUSamples=sum(r["video"]["gpuEndToDisplayMS"]["count"] for r in rows),
                over26ms=sum(r["video"]["displayGrid120Hz"]["over26ms"] for r in rows),
                meanPostPullFrames=ratio(sum(r["postPullQueueFrameSum"] for r in rows),
                                         sum(r["audioPulls"] for r in rows)),
                videoMbps=ratio(sum(r["videoMbps"] * r["counterSeconds"] for r in rows),
                                sum(r["counterSeconds"] for r in rows)),
                maxThermalState=max(r["maxThermalState"] for r in rows))


if __name__ == "__main__":
    if len(sys.argv) != 2:
        sys.exit("Pass one local Build 11 PlaybackSessions launch folder.")
    try:
        print(json.dumps(summarize(sections(Path(sys.argv[1]))), indent=2, allow_nan=False))
    except (OSError, KeyError, ValueError, TypeError, OverflowError):
        sys.exit("Cannot summarize this session. Check build, section sequence and file format.")
