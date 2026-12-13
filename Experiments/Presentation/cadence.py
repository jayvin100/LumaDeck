"""Validate the fullscreen immediate vs 120 Hz request series, one row per visit."""
import json
import math
import sys


def visits(path):
    rows = []
    pending = None
    with open(path) as stream:
        for line in stream:
            if line.startswith("trial "):
                if pending:
                    raise ValueError("Missing visit")
                _, clip, mode, schedule, profile = line.split()
                pending = (clip, mode, schedule, profile)
            elif line.startswith("{"):
                row = json.loads(line)
                if not pending or pending[1:] != (row["mode"], row["schedule"], row["profile"]):
                    raise ValueError("Mismatched visit")
                rows.append((pending[0], row))
                pending = None
    first = [("reference", "arrival"), ("reference", "hint120"),
             ("motion", "hint120"), ("motion", "arrival")]
    if pending or [(clip, r["schedule"]) for clip, r in rows] != first + first[::-1]:
        raise ValueError("Expected the complete reversed series")
    if len({r["drawableHeight"] for _, r in rows}) != 1:
        raise ValueError("Drawable height changed")
    for clip, r in rows:
        c = r["counts"]
        shown = c["presented"]
        deadlines = c["displayDeadlines"]
        grid = c["displayGrid120Hz"]
        if (r["mode"] != "Playback" or r["profile"] != "steady5994" or not r["fullscreen"]
                or r["latencyCritical"] or r["badgeLayout"] or r["drawableWidth"] != 3024
                or r["drawableCount"] != 3 or (r["callbacks"] > 0) != (r["schedule"] == "hint120")
                or c["due"] != 2160 or c["due"] != shown+c["skipped"]+c["rejected"]+c["replaced"]
                or c["intervalMS"]["count"] != shown-1 or c["latencyMS"]["count"] != shown
                or c["gpuEndToDisplayMS"]["count"] != shown or c["drawableWaitMS"]["count"] != shown+c["skipped"]
                or sum(grid[k] for k in ("one", "two", "three", "four", "fiveOrMore", "offGrid")) != shown-1
                or sum(deadlines.values()) != shown or deadlines["onTime"] != c["within25ms"]
                or deadlines["unknown"]):
            raise ValueError(f"Unmatched samples or unexpected configuration for {clip}")
    return rows


if __name__ == "__main__":
    print("clip schedule nominal-Hz link-p50 shown due within25 gpu-late after-gpu off-grid over26 rms lat95 post95 source-error")
    for clip, row in visits(sys.argv[1]):
        c = row["counts"]
        d, g, interval = c["displayDeadlines"], c["displayGrid120Hz"], c["intervalMS"]
        rms = math.sqrt(interval["variance"] + (interval["mean"] - 1001/60)**2)
        print(clip, row["schedule"], row.get("nominalRefreshHz"), row["linkPeriodMS"].get("p50"),
              c["presented"], c["due"], c["within25ms"], d["gpuFinishedLate"], d["displayedLateAfterGPU"],
              g["offGrid"], g["over26ms"], round(rms, 3), c["latencyMS"]["p95"],
              c["gpuEndToDisplayMS"]["p95"], round(c["maxProfileErrorMS"], 3))
