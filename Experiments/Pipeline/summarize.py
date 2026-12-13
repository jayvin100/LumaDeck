"""Summarize paired synthetic engine logs without averaging block percentiles."""
import json
import math
import statistics
import sys
from collections import defaultdict


def percentile(samples, pct):
    return sorted(samples)[math.ceil(len(samples) * pct / 100) - 1]


def load(path):
    runs = defaultdict(list)
    trial = None
    with open(path) as stream:
        for line in stream:
            if line.startswith("trial "):
                if trial is not None:
                    raise ValueError("Previous trial has no data")
                trial = line.strip()[6:]
            if line.startswith("raw "):
                if not trial:
                    raise ValueError("Unexpected sample outside a trial")
                block = json.loads(line[4:])
                for key in ("gpuMS", "arrivalToWaitReturnMS"):
                    if len(block[key]) != 360 or not all(math.isfinite(x) and x > 0 for x in block[key]):
                        raise ValueError(f"Bad samples for {trial} {key}")
                runs[trial].append(block)
                trial = None
    if "fixture Strips" in runs:
        methods, clips = ("Advanced", "Strips"), {"fixture", "motion"}
    elif "fixture cooperative-base" in runs:
        clips = {"fixture", "motion"}
        methods = ("cooperative-base", "cooperative-selective" if "fixture cooperative-selective" in runs else "cooperative")
    elif any(name.endswith((" Packed", " Hybrid", " Directional")) for name in runs):
        methods = ("Advanced", "Playback", "Packed", "Hybrid", "Directional")
        clips = {name.split()[0] for name in runs}
        if len(clips) != 1 or not clips <= {"fixture", "motion", "reference"}:
            raise ValueError("One gated challenger log per clip is required")
    else:
        methods = ("Advanced", "Cubic") if "fixture Cubic" in runs else ("Advanced", "Playback", "MetalFX", "Direct")
        clips = {"fixture", "motion"}
    required = {f"{clip} {method}" for clip in clips for method in methods}
    if set(runs) != required or trial or any(len(v) != 2 for v in runs.values()):
        raise ValueError("Expected two complete visits to all engine/clip combinations")
    return runs


if __name__ == "__main__":
    print("clip method n mean p50 p90 p95 p99 max first-p95 second-p95 wait-p95 wait-over-16.67")
    for trial, visits in sorted(load(sys.argv[1]).items()):
        first, second = [v["gpuMS"] for v in visits]
        times = first + second
        waits = sum((v["arrivalToWaitReturnMS"] for v in visits), [])
        stats = [statistics.mean(times), percentile(times, 50), percentile(times, 90), percentile(times, 95),
                 percentile(times, 99), max(times), percentile(first, 95), percentile(second, 95),
                 percentile(waits, 95)]
        print(trial, len(times), *(f"{x:.3f}" for x in stats), sum(t > 1000 / 60 for t in waits))
