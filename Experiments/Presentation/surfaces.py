"""Validate the complete reversed visit series and report per-visit timing."""
import json
import math
import sys


def visits(path):
    with open(path) as stream:
        data = [json.loads(line) for line in stream if line.startswith("{")]
    first = [(False, True), (True, False), (True, True), (False, False)]
    if [(r["fullscreen"], r["latencyCritical"]) for r in data] != first + first[::-1]:
        raise ValueError("Expected complete reversed surface visits")
    if len({(r["profile"], r["counts"]["due"]) for r in data}) != 1:
        raise ValueError("Inconsistent profiles or counts")
    return data


if __name__ == "__main__":
    print("height fullscreen critical shown due within25 over26 interval-rms lat50 lat95 gpu95 post50 post95 wait95 max-source-error")
    for r in visits(sys.argv[1]):
        c = r["counts"]
        shown = c["presented"]
        if (r["badgeLayout"] or r["mode"] != "Playback" or r["schedule"] != "arrival" or
                r["drawableWidth"] != 3024 or c["due"] != shown+c["skipped"]+c["rejected"]+c["replaced"] or
                c["gpuEndToDisplayMS"]["count"] != shown or c["intervalMS"]["count"] != shown-1 or
                c["drawableWaitMS"]["count"] != shown+c["skipped"]):
            raise ValueError("Unmatched display samples or unexpected configuration")
        period = 1001/60 if r["profile"].endswith("5994") else 1000/60
        rms = math.sqrt(c["intervalMS"]["variance"] + (c["intervalMS"]["mean"] - period)**2)
        print(r["drawableHeight"], int(r["fullscreen"]), int(r["latencyCritical"]), shown, c["due"],
              c["within25ms"], c["displayGrid120Hz"]["over26ms"], round(rms, 3),
              c["latencyMS"]["p50"], c["latencyMS"]["p95"], c["gpuMS"]["p95"],
              c["gpuEndToDisplayMS"]["p50"], c["gpuEndToDisplayMS"]["p95"],
              c["drawableWaitMS"]["p95"], round(c["maxProfileErrorMS"], 3))
