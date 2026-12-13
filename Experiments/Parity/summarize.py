"""Summarize complete paired cost visits by clip and report order sensitivity."""
from collections import defaultdict
import json
import math
import sys


def p95(values):
    return sorted(values)[math.ceil(len(values) * .95) - 1]


def read(paths):
    visits = defaultdict(list)
    for path in paths:
        with open(path) as stream:
            for line in stream:
                if not line.startswith("paired "):
                    continue
                _, clip, payload = line.split(maxsplit=2)
                pair = json.loads(payload)
                for k in ("playbackMS", "hqMS"):
                    if len(pair[k]) != 480 or not all(math.isfinite(v) and v > 0 for v in pair[k]):
                        raise ValueError(f"Incomplete or invalid {clip} {k} samples")
                visits[clip].append(pair)
    if not visits:
        raise ValueError("No complete paired visits")
    return visits


if __name__ == "__main__":
    print("clip visit n playback-p95 hq-p95 ratio playback-first-ratio hq-first-ratio")
    for clip, blocks in read(sys.argv[1:]).items():
        for i, block in enumerate(blocks, 1):
            native, hq = block["playbackMS"], block["hqMS"]
            a, b = p95(native), p95(hq)
            # The 120-pair warmup counts in the alternation of first arm.
            ratios = []
            for order in (0, 1):
                positions = [j for j in range(480) if (j + j // 120 + 1) % 2 == order]
                ratios.append(p95([hq[j] for j in positions]) / p95([native[j] for j in positions]))
            print(clip, i, len(native), *(f"{v:.3f}" for v in (a, b, b/a, *ratios)))
