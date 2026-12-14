"""Summarise picture-spacing visits: one block per visit, then one table per series.

    python3 -B Experiments/Presentation/spacing.py <series directory>
    python3 -B Experiments/Presentation/spacing.py --test

Reads the per-picture records and the result lines that spacing.sh leaves in an
ignored directory. Presented times come from the drawable's presented handler.
The display path is judged from timing alone. That is a signature, never proof
of direct presentation.
"""
import csv
import json
import math
import pathlib
import sys

SLOW_MS = 13.0     # median of ready-to-screen at or above this marks a window as the slow path
WINDOW_S = 2.0
WINDOW_MIN = 20


def rank(values, share):
    """Nearest-rank percentile of unbinned samples."""
    ordered = sorted(values)
    return ordered[max(0, math.ceil(share * len(ordered)) - 1)] if ordered else None


def spread(values):
    if not values:
        return None, None
    mean = sum(values) / len(values)
    sd = math.sqrt(sum((v - mean) ** 2 for v in values) / (len(values) - 1)) if len(values) > 1 else 0.0
    return mean, sd


def read_record(path):
    """Measured pictures only, in source order. Times in host-clock seconds, None when absent."""
    rows = []
    with open(path, newline="") as stream:
        for raw in csv.DictReader(stream):
            if raw["measured"] != "1":
                continue
            time = lambda key: float(raw[key]) if raw[key] else None
            rows.append(dict(seq=int(raw["sequence"]), bytes=int(raw["bytes"]), key=raw["keyframe"] == "1",
                             small=raw["class"] == "small", arrival=time("arrival"), decoded=time("decoded"),
                             submitted=time("submitted"), gpu_start=time("gpuStart"), gpu_end=time("gpuEnd"),
                             shown=time("presented"), target=time("target"), held=raw["held"] == "1",
                             outcome=raw["outcome"]))
    if not rows or any(b["seq"] != a["seq"] + 1 for a, b in zip(rows, rows[1:])):
        raise ValueError(f"Incomplete picture record {path}")
    return rows


def ready(row):
    """When the picture could first go on screen: GPU end, or its requested time if that is later."""
    return max(row["gpu_end"], row["target"] or 0.0)


def spacing(rows, step, period):
    """Classify the on-screen interval between each pair of consecutive large pictures.

    The expected interval is the source gap in display steps: 8 for one new
    picture every second source period at 59.94 Hz on a 4.167 ms step.
    """
    large = [r for r in rows if not r["small"]]
    out = dict(pairs=0, exact=0, offOne=0, offMore=0, missing=0, offGrid=0, steps={})
    for a, b in zip(large, large[1:]):
        out["pairs"] += 1
        if a["shown"] is None or b["shown"] is None:
            out["missing"] += 1
            continue
        interval = 1000 * (b["shown"] - a["shown"])
        steps = round(interval / step)
        if abs(interval - steps * step) > 0.5:
            out["offGrid"] += 1
        error = steps - round((b["seq"] - a["seq"]) * period / step)
        out["exact" if error == 0 else "offOne" if abs(error) == 1 else "offMore"] += 1
        if b["seq"] - a["seq"] == 2:
            out["steps"][steps] = out["steps"].get(steps, 0) + 1
    return out


def after_refinement(rows, step, period):
    """For each new picture, refinement, new picture triple: how many steps after its
    picture the refinement went on screen, and whether the next new picture kept cadence."""
    table = {}
    for a, s, b in zip(rows, rows[1:], rows[2:]):
        if a["small"] or not s["small"] or b["small"] or None in (a["shown"], s["shown"], b["shown"]):
            continue
        lead = round(1000 * (s["shown"] - a["shown"]) / step)
        exact = round(1000 * (b["shown"] - a["shown"]) / step) == round(2 * period / step)
        cell = table.setdefault(lead, [0, 0])
        cell[0] += 1
        cell[1] += exact
    return table


def signature(rows, step):
    """Timing evidence of the display path. Not proof of how the system presented."""
    shown = [r for r in rows if r["shown"] is not None]
    intervals = [round(1000 * (b["shown"] - a["shown"]) / step) for a, b in zip(shown, shown[1:])]
    odd = sum(n % 2 for n in intervals)
    post = [1000 * (r["shown"] - r["gpu_end"]) for r in shown if r["gpu_end"]]
    large = [r for r in shown if not r["small"] and r["gpu_end"]]
    windows, slow = 0, 0
    if large:
        origin = large[0]["arrival"]
        groups = {}
        for r in large:
            groups.setdefault(int((r["arrival"] - origin) / WINDOW_S), []).append(1000 * (r["shown"] - ready(r)))
        for values in groups.values():
            if len(values) >= WINDOW_MIN:
                windows += 1
                slow += rank(values, 0.5) >= SLOW_MS
    reasons = []
    if windows == 0:
        reasons.append("too few new pictures shown to judge")
    if slow:
        reasons.append(f"{slow} of {windows} windows at or over {SLOW_MS:g} ms from ready to screen")
    if intervals and odd == 0:
        reasons.append("every on-screen interval an even number of steps")
    return dict(oddShare=odd / len(intervals) if intervals else None, intervals=len(intervals),
                postGPUp10=rank(post, 0.1), postGPUp50=rank(post, 0.5), windows=windows, slowWindows=slow,
                slowPath=bool(reasons), reasons=reasons)


def classes(rows):
    """Latency and GPU time for new pictures and for refinements separately."""
    out = {}
    for name, small in (("large", False), ("small", True)):
        group = [r for r in rows if r["small"] == small]
        shown = [r for r in group if r["shown"] is not None]
        drawn = [r for r in group if r["gpu_end"] and r["gpu_start"]]
        latency = [1000 * (r["shown"] - r["arrival"]) for r in shown]
        gpu = [1000 * (r["gpu_end"] - r["gpu_start"]) for r in drawn]
        mean, _ = spread(latency)
        gpu_mean, gpu_sd = spread(gpu)
        to_gpu, _ = spread([1000 * (r["gpu_end"] - r["arrival"]) for r in drawn])
        sizes = sorted(r["bytes"] for r in group)
        out[name] = dict(count=len(group), shown=len(shown), latencyMean=mean, latencyP90=rank(latency, 0.9),
                         gpuMean=gpu_mean, gpuSD=gpu_sd, arrivalToGPUEnd=to_gpu,
                         medianBytes=sizes[len(sizes) // 2] if sizes else None)
    return out


def summarise(rows, step, period):
    intervals = [[], []]
    for a, b in zip(rows, rows[1:]):
        intervals[b["small"]].append(1000 * (b["arrival"] - a["arrival"]))
    outcome = lambda name: sum(r["outcome"] == name for r in rows)
    late = [r for r in rows if r["target"] and r["submitted"] and r["submitted"] >= r["target"]]
    return dict(due=len(rows), spacing=spacing(rows, step, period), after=after_refinement(rows, step, period),
                classes=classes(rows), signature=signature(rows, step),
                replaced=outcome("replaced") + outcome("replaced-after-wait"), skipped=outcome("skipped"),
                rejected=outcome("rejected"), held=sum(r["held"] for r in rows),
                alternating=sum(a["small"] != b["small"] for a, b in zip(rows, rows[1:])) / max(1, len(rows) - 1),
                intoLarge=spread(intervals[0]), intoSmall=spread(intervals[1]), lateTargets=len(late))


def conditions(result):
    """What the run reported about the display and the machine."""
    samples = result.get("samples", [])
    headroom = [s["headroom"] for s in samples if "headroom" in s]
    notes = []
    if not result.get("fullscreen") or result.get("badgeLayout") or not result.get("displaySync") \
            or result.get("drawableCount") != 3:
        notes.append("not the fullscreen playback surface")
    if any(s.get("lowPower") for s in samples):
        notes.append("Low Power Mode")
    if any(s.get("thermal", 0) > 0 for s in samples):
        notes.append("thermal state above nominal")
    if any(s.get("pointerMoved") for s in samples):
        notes.append(f"pointer moved in {sum(bool(s.get('pointerMoved')) for s in samples)} samples")
    if headroom and max(headroom) - min(headroom) > 0.01:
        notes.append("headroom changed")
    return dict(headroom=(min(headroom), max(headroom)) if headroom else None,
                lowPower=any(s.get("lowPower") for s in samples),
                thermal=max((s.get("thermal", 0) for s in samples), default=None), notes=notes,
                configured=not notes or notes[0] != "not the fullscreen playback surface")


def arm_name(result):
    schedule, ms = result["schedule"], result.get("targetDelayMS")
    if result["mode"] == "Advanced" and schedule == "arrival":
        return "dense"
    if schedule == "arrival":
        return "immediate" if result["mode"] == "Playback" else result["mode"]
    return f"timed{ms:g}" if schedule == "timed" else schedule


def load(directory):
    """Each visit line in run.log is followed by that visit's result line."""
    directory = pathlib.Path(directory)
    visits, pending = [], None
    for line in (directory / "run.log").read_text().splitlines():
        if line.startswith("visit "):
            if pending:
                raise ValueError(f"Visit {pending[0]} has no result")
            _, number, arm, record = line.split()
            pending = (int(number), arm, record)
        elif line.startswith("{"):
            if not pending:
                raise ValueError("Result without a visit")
            result = json.loads(line)
            if arm_name(result) != pending[1]:
                raise ValueError(f"Visit {pending[0]} ran {arm_name(result)}, expected {pending[1]}")
            visits.append(dict(number=pending[0], arm=pending[1], result=result,
                               rows=read_record(directory / pending[2])))
            pending = None
    if pending or not visits:
        raise ValueError("Incomplete series")
    for visit in visits:
        result = visit["result"]
        visit["step"] = result.get("displayStepMS") or 1000 / 240
        visit["period"] = 1001 / 60 if result["profile"].endswith("5994") else 1000 / 60
        visit["summary"] = summarise(visit["rows"], visit["step"], visit["period"])
        visit["conditions"] = conditions(result)
        if result["counts"]["due"] != len(visit["rows"]):
            raise ValueError(f"Visit {visit['number']} record does not match its result")
        visit["valid"] = not visit["summary"]["signature"]["slowPath"] and visit["conditions"]["configured"]
    return visits


def pool(visits):
    """One arm across its visits. Counts add. Means and percentiles use the pooled pictures."""
    rows = [r for v in visits for r in v["rows"]]
    parts = [v["summary"] for v in visits]
    total = lambda key: sum(p["spacing"][key] for p in parts)
    return dict(visits=len(visits), valid=all(v["valid"] for v in visits), classes=classes(rows),
                spacing={key: total(key) for key in ("pairs", "exact", "offOne", "offMore", "missing")},
                replaced=sum(p["replaced"] for p in parts), skipped=sum(p["skipped"] for p in parts),
                held=sum(p["held"] for p in parts), small=sum(p["classes"]["small"]["count"] for p in parts),
                oddShare=sum(p["signature"]["oddShare"] * p["signature"]["intervals"] for p in parts
                             if p["signature"]["intervals"]) / max(1, sum(p["signature"]["intervals"] for p in parts)),
                postGPUp10=rank([1000 * (r["shown"] - r["gpu_end"]) for r in rows if r["shown"] and r["gpu_end"]], 0.1),
                postGPUp50=rank([1000 * (r["shown"] - r["gpu_end"]) for r in rows if r["shown"] and r["gpu_end"]], 0.5),
                each=parts)


def verdict(arm, base):
    """Stop conditions against immediate. A rise no larger than the difference between the
    two immediate visits cannot be told from run-to-run noise and is reported as such."""
    if not base["valid"]:
        return "no reference: immediate invalid"
    if not arm["valid"]:
        return "invalid: slow-path signature"
    def gap(get):
        values = [get(p) for p in base["each"]]
        return max(values) - min(values) if len(values) > 1 else 0.0
    checks = [
        ("new-picture mean", arm["classes"]["large"]["latencyMean"] - base["classes"]["large"]["latencyMean"],
         gap(lambda p: p["classes"]["large"]["latencyMean"]), "ms"),
        ("new-picture p90", arm["classes"]["large"]["latencyP90"] - base["classes"]["large"]["latencyP90"],
         gap(lambda p: p["classes"]["large"]["latencyP90"]), "ms"),
        ("replaced", arm["replaced"] - base["replaced"], gap(lambda p: p["replaced"]), ""),
        ("skipped", arm["skipped"] - base["skipped"], gap(lambda p: p["skipped"]), ""),
    ]
    rejected = [f"{name} +{rise:.2f}{unit}" if unit else f"{name} +{rise:g}"
                for name, rise, noise, unit in checks if rise > noise + 1e-9]
    doubtful = [f"{name} +{rise:.2f}{unit}" if unit else f"{name} +{rise:g}"
                for name, rise, noise, unit in checks if 1e-9 < rise <= noise + 1e-9]
    if rejected:
        return "REJECT: " + ", ".join(rejected + doubtful)
    if doubtful:
        return "rise within immediate's own spread: " + ", ".join(doubtful)
    return "passes the stop conditions"


def percent(part, whole):
    return f"{100 * part / whole:5.1f}%" if whole else "    –"


def number(value, form="{:6.2f}"):
    return form.format(value) if value is not None else "     –"


def describe(visit):
    s, c, result = visit["summary"], visit["conditions"], visit["result"]
    sp, sig, counts = s["spacing"], s["signature"], result["counts"]
    big, small = s["classes"]["large"], s["classes"]["small"]
    lines = [f"visit {visit['number']} · {visit['arm']} · {result['profile']} · "
             f"{'valid' if visit['valid'] else 'INVALID for comparison'}"]
    lines.append(f"  pictures {s['due']}: new {big['count']} (median {big['medianBytes']} B), "
                 f"refinements {small['count']} (median {small['medianBytes']} B); the size rule fired "
                 f"{small['count']} times, classes alternated on {100 * s['alternating']:.1f}% of pictures, "
                 f"held {s['held']}")
    lines.append(f"  arrivals: into new {number(s['intoLarge'][0])} ms (SD {number(s['intoLarge'][1], '{:.2f}')}), "
                 f"into refinement {number(s['intoSmall'][0])} ms (SD {number(s['intoSmall'][1], '{:.2f}')}), "
                 f"{counts['inputFPS']:.3f} a second, largest profile error {counts['maxProfileErrorMS']:.2f} ms")
    histogram = ", ".join(f"{k}: {percent(n, sum(sp['steps'].values())).strip()}" for k, n in sorted(sp["steps"].items()))
    lines.append(f"  new to new, {sp['pairs']} intervals: exact {percent(sp['exact'], sp['pairs']).strip()}, "
                 f"one step off {percent(sp['offOne'], sp['pairs']).strip()}, two or more "
                 f"{percent(sp['offMore'], sp['pairs']).strip()}, not both shown "
                 f"{percent(sp['missing'], sp['pairs']).strip()}; in steps {histogram or 'none'}; "
                 f"off the step grid {sp['offGrid']}")
    after = "; ".join(f"{lead} step{'' if lead == 1 else 's'} after: {n}, next new exact {percent(exact, n).strip()}"
                      for lead, (n, exact) in sorted(s["after"].items()) if n >= 10)
    lines.append(f"  refinement on screen {after or 'no refinements'}")
    for label, group in (("new", big), ("refinement", small)):
        lines.append(f"  {label}: arrival to screen mean {number(group['latencyMean'])} p90 {number(group['latencyP90'])} ms, "
                     f"GPU {number(group['gpuMean'])} ms (SD {number(group['gpuSD'], '{:.2f}')}), "
                     f"arrival to GPU end {number(group['arrivalToGPUEnd'])} ms, shown {group['shown']} of {group['count']}")
    lines.append(f"  replaced {s['replaced']}, skipped {s['skipped']}, rejected {s['rejected']}"
                 + (f", targets already due at submit {s['lateTargets']}" if result.get("targetDelayMS") else ""))
    lines.append(f"  timing signature: odd-step intervals {percent(sig['oddShare'] or 0, 1).strip()}, GPU end to screen "
                 f"p10 {number(sig['postGPUp10'], '{:.2f}')} median {number(sig['postGPUp50'], '{:.2f}')} ms, "
                 f"slow windows {sig['slowWindows']} of {sig['windows']}"
                 + ("".join(f"; {reason}" for reason in sig["reasons"])))
    head = c["headroom"]
    lines.append(f"  display step {visit['step']:.3f} ms, headroom "
                 + (f"{head[0]:.2f} to {head[1]:.2f}" if head else "unknown")
                 + f", Low Power Mode {'on' if c['lowPower'] else 'off'}, thermal state {c['thermal']}"
                 + f", own tone mapping {'no' if result.get('systemToneMap') else 'yes'}"
                 + ("".join(f"; {note}" for note in c["notes"])))
    return "\n".join(lines)


def table(visits):
    order = []
    for visit in visits:
        if visit["arm"] not in order:
            order.append(visit["arm"])
    arms = {arm: pool([v for v in visits if v["arm"] == arm]) for arm in order}
    base = arms.get("immediate")
    lines = ["arm          visits valid | exact  ±1 step  ≥2 steps  missing | new→screen mean / p90 | "
             "refinement mean / p90 | GPU new (SD) | GPU refn (SD) | repl skip held | odd steps | GPU end→screen p10 / p50"]
    for name, a in arms.items():
        sp, big, small = a["spacing"], a["classes"]["large"], a["classes"]["small"]
        lines.append(
            f"{name:<12} {a['visits']:>6} {'yes' if a['valid'] else 'NO':>5} | "
            f"{percent(sp['exact'], sp['pairs'])} {percent(sp['offOne'], sp['pairs'])}   {percent(sp['offMore'], sp['pairs'])}  "
            f"{percent(sp['missing'], sp['pairs'])}  | {number(big['latencyMean']):>13} / {number(big['latencyP90'])} | "
            f"{number(small['latencyMean']):>13} / {number(small['latencyP90'])} | "
            f"{number(big['gpuMean'], '{:5.2f}')} ({number(big['gpuSD'], '{:.2f}')}) | "
            f"{number(small['gpuMean'], '{:5.2f}')} ({number(small['gpuSD'], '{:.2f}')})  | "
            f"{a['replaced']:>4} {a['skipped']:>4} {a['held']:>4} | {percent(a['oddShare'], 1):>9} | "
            f"{number(a['postGPUp10'], '{:5.2f}')} / {number(a['postGPUp50'], '{:5.2f}')}")
    lines.append("")
    if base is None:
        lines.append("No immediate arm in this series, so no stop conditions were applied.")
    else:
        for name, a in arms.items():
            if name != "immediate":
                lines.append(f"{name}: {verdict(a, base)}")
        if not base["valid"]:
            lines.append("immediate: invalid for comparison (slow-path signature or wrong surface)")
    return "\n".join(lines)


def synthetic(lead, late, n=400, post=3.0, drop=None, shift=0.0):
    """Pairs on a 59.94 Hz source and a 1/240 s grid. `lead`: steps from a new picture to its
    refinement. `late`: extra steps added to every second new picture."""
    step, rows = 1 / 240, []
    for pair in range(n):
        base = 100 + pair * 8 * step
        for small in (False, True):
            seq = 2 * pair + 1 + small
            shown = base + (lead * step if small else (late * step if pair % 2 else 0)) + 0.014 + shift
            arrival = base + (0.0144 if small else 0) - 0.004
            gpu_end = shown - post / 1000
            missing = drop is not None and seq == drop
            rows.append(dict(seq=seq, bytes=1500 if small else 29000, key=False, small=small, arrival=arrival,
                             decoded=arrival + 0.002, submitted=None if missing else arrival + 0.003,
                             gpu_start=None if missing else gpu_end - (0.004 if small else 0.009),
                             gpu_end=None if missing else gpu_end, shown=None if missing else shown,
                             target=None, held=False, outcome="replaced" if missing else "shown"))
    return rows


def selftest():
    step, period = 1000 / 240, 1001 / 60
    assert rank([1, 2, 3, 4, 5, 6, 7, 8, 9, 10], 0.9) == 9 and rank([5], 0.1) == 5 and rank([], 0.5) is None
    assert spread([2, 4, 4, 4, 5, 5, 7, 9])[0] == 5 and abs(spread([1, 3])[1] - math.sqrt(2)) < 1e-12

    good = summarise(synthetic(3, 0), step, period)
    assert good["spacing"] == dict(pairs=399, exact=399, offOne=0, offMore=0, missing=0, offGrid=0, steps={8: 399})
    assert good["after"] == {3: [399, 399]} and good["alternating"] == 1 and good["signature"]["oddShare"] == 1
    assert not good["signature"]["slowPath"] and abs(good["signature"]["postGPUp50"] - 3) < 1e-6
    assert abs(good["classes"]["large"]["gpuMean"] - 9) < 1e-6 and good["classes"]["small"]["gpuSD"] < 1e-6
    assert abs(good["classes"]["large"]["latencyMean"] - 18) < 1e-6
    assert abs(good["classes"]["small"]["latencyMean"] - (3 * step + 14 + 4 - 14.4)) < 1e-6
    assert abs(good["intoSmall"][0] - 14.4) < 1e-6 and abs(good["intoLarge"][0] - (8 * step - 14.4)) < 1e-6

    early = summarise(synthetic(2, 1), step, period)   # new pictures alternate 9 and 7 steps
    assert early["spacing"]["exact"] == 0 and early["spacing"]["offOne"] == 399
    assert early["spacing"]["steps"] == {9: 200, 7: 199} and early["after"] == {2: [200, 0], 1: [199, 0]}
    assert 0 < early["signature"]["oddShare"] < 1 and not early["signature"]["slowPath"]

    far = summarise(synthetic(3, 2), step, period)
    assert far["spacing"]["offMore"] == 399

    slow = summarise(synthetic(4, 0, post=20), step, period)   # even steps only and 20 ms after GPU end
    assert slow["signature"]["slowPath"] and slow["signature"]["oddShare"] == 0
    assert slow["signature"]["slowWindows"] == slow["signature"]["windows"] > 0 and len(slow["signature"]["reasons"]) == 2
    assert summarise(synthetic(4, 0), step, period)["signature"]["reasons"] == ["every on-screen interval an even number of steps"]

    timed = synthetic(3, 0, post=16)
    for row in timed:
        row["target"] = row["shown"] - 0.002       # late GPU end is not the cause: the target is
    assert not summarise(timed, step, period)["signature"]["slowPath"]

    gap = summarise(synthetic(3, 0, drop=201), step, period)
    assert gap["spacing"]["missing"] == 2 and gap["spacing"]["exact"] == 397 and gap["replaced"] == 1
    assert gap["classes"]["large"]["shown"] == 399 and gap["classes"]["large"]["count"] == 400

    def visit(rows, valid=True):
        return dict(rows=rows, valid=valid, summary=summarise(rows, step, period))
    base = pool([visit(synthetic(3, 0)), visit(synthetic(3, 0, shift=0.0002))])
    assert base["spacing"]["pairs"] == 798 and base["valid"] and base["visits"] == 2
    assert verdict(pool([visit(synthetic(3, 0))]), base) == "passes the stop conditions"
    assert verdict(pool([visit(synthetic(3, 0, shift=0.0002))]), base).startswith("rise within immediate's own spread")
    assert verdict(pool([visit(synthetic(3, 0, shift=0.001))]), base).startswith("REJECT: new-picture mean +0.90ms")
    assert verdict(pool([visit(synthetic(3, 0, drop=201))]), base) == "REJECT: replaced +1"
    assert verdict(pool([visit(synthetic(3, 0), valid=False)]), base) == "invalid: slow-path signature"
    assert verdict(base, pool([visit(synthetic(3, 0), valid=False)])) == "no reference: immediate invalid"

    result = dict(fullscreen=True, badgeLayout=False, displaySync=True, drawableCount=3,
                  samples=[dict(headroom=2.0, lowPower=False, thermal=0, pointerMoved=False),
                           dict(headroom=2.0, lowPower=False, thermal=1, pointerMoved=True)])
    state = conditions(result)
    assert state["configured"] and state["thermal"] == 1 and state["headroom"] == (2.0, 2.0)
    assert state["notes"] == ["thermal state above nominal", "pointer moved in 1 samples"]
    assert not conditions(dict(result, fullscreen=False))["configured"]
    assert arm_name(dict(mode="Playback", schedule="timed", targetDelayMS=17.0)) == "timed17"
    assert arm_name(dict(mode="Advanced", schedule="arrival")) == "dense"
    assert arm_name(dict(mode="Playback", schedule="arrival")) == "immediate"
    assert arm_name(dict(mode="Playback", schedule="hold-small", targetDelayMS=None)) == "hold-small"
    print("Verified spacing summaries, the display-path signature and the stop conditions.")


if __name__ == "__main__":
    if sys.argv[1:] == ["--test"]:
        selftest()
    elif len(sys.argv) == 2:
        series = load(sys.argv[1])
        for entry in series:
            print(describe(entry))
            print()
        print(table(series))
    else:
        sys.exit("usage: spacing.py <series directory> | --test")
