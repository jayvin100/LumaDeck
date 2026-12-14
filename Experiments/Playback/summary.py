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


def depth_trends(rows):
    """Describe stable stretches. A queue trend alone cannot identify clock drift."""
    result, points = [], []
    elapsed = 0

    def finish():
        if len(points) >= 5:
            x0, y0 = (sum(axis) / len(points) for axis in zip(*points))
            xx = sum((x - x0)**2 for x, _ in points)
            yy = sum((y - y0)**2 for _, y in points)
            xy = sum((x - x0)*(y - y0) for x, y in points)
            result.append(dict(sections=len(points), queueSlopePPMAt48k=ratio(xy, xx * .048),
                               rSquared=ratio(xy * xy, xx * yy)))
        points.clear()

    for row in rows:
        seconds = row["counterSeconds"]
        if (not row["settled"] or row["hiddenTicks"] or not row["audioPulls"]
                or not 59 <= seconds <= 61 or any(row[k] for k in (
                    "audioGaps", "audioDrops", "audioPaddingFrames", "audioClockJumps"))
                or abs(row["renderedAudioFrames"] / seconds - 48000) > 480):
            finish()
        else:
            if row["video"].get("launch") is not None:
                finish()
            points.append((elapsed + seconds/2, row["postPullQueueFrameSum"] / row["audioPulls"]))
        elapsed += seconds
    finish()
    return result


def display_windows(rows):
    # These are timing signatures, not a measurement of panel refresh or scanout.
    result = {}
    for row in rows:
        windows = row["video"]["slices"]
        if len(windows) != 31:
            raise ValueError("Invalid window count")
        for w in windows[:30]:  # exclude the unbounded rollover tail
            n, grid = w["matched"], w["grid"]
            intervals = sum(grid[k] for k in ("one", "two", "three", "four", "fiveOrMore", "offGrid"))
            if not w["presented"]:
                continue
            if n < 90 or intervals < 90 or n < .95*w["presented"]:
                label = "insufficient"
            elif grid["offGrid"] <= intervals*.05 and w["postGPUSumMS"] >= n*18:
                label = "gridAlignedHighDelay"
            elif w["postGPUSumMS"] <= n*14:
                label = "lowDelay"
            else:
                label = "other"
            group = result.setdefault(label, dict(windows=0))
            group["windows"] += 1
            for key in ("ticks", "visible", "fullscreen", "active", "key", "transitioning",
                        "overlay", "badge", "lowPower", "hdr"):
                group[key] = group.get(key, 0) + w["display"][key]
    return result


def summarize(rows):
    rows = list(rows)
    if (not rows or rows[0]["build"] not in ("11", "12", "13", "14", "15", "16")
            or any(r["live"] is not True or r["build"] != rows[0]["build"] for r in rows)):
        raise ValueError("Expected one live launch from build 11 through 16")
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
    totals["depthTrends"] = depth_trends(rows)
    for field in ("arrivalToPresentationMS", "gpuEndToDisplayMS", "arrivalToDecodedMS", "gpuMS"):
        values = [r["video"][field] for r in rows if field in r["video"]]
        values = [v for v in values if v.get("mean") is not None]
        totals[field] = ratio(sum(v["count"] * v["mean"] for v in values), sum(v["count"] for v in values))
    if rows[0]["build"] in ("13", "14", "15", "16"):
        requests = []
        for row in rows:
            launch = row["video"].get("launch")
            if launch is None:
                continue
            request = launch["stream"]
            path, kbps = request["path"], request["kbps"]
            if path not in ("local", "tunnel", "wireGuard", "psn") or type(kbps) is not int or not 8000 <= kbps <= 40000:
                raise ValueError("Invalid stream request")
            requests.append(dict(path=path, kbps=kbps))
        totals["streamRequests"] = requests
    if rows[0]["build"] in ("12", "13", "14", "15", "16"):
        totals["displayWindows"] = display_windows(rows)
        rx = [r["receiveWork"]["receiver"] for r in rows]
        totals["receiver"] = {k: sum(d[k] for d in rx) for k in (
            "frames", "matched", "repairs", "noParity", "expiries", "skippedPackets", "queueOver4ms",
            "assemblyMS", "queueMS", "pairs", "deliveryGaps", "gapsWithQueue4ms",
            "gapsWithFirstPacketGap", "targets", "rtts", "losses", "targetSum", "rttSum", "lossSum")}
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
        sys.exit("Pass one local Build 11 through 14 PlaybackSessions launch folder.")
    try:
        print(json.dumps(summarize(sections(Path(sys.argv[1]))), indent=2, allow_nan=False))
    except (OSError, KeyError, ValueError, TypeError, OverflowError):
        sys.exit("Cannot summarize this session. Check build, section sequence and file format.")
