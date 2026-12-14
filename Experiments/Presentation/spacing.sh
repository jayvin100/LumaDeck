#!/bin/bash
# Picture spacing on a 30-in-60 stream. Offline and console-free: synthetic
# input through the production decoder and renderer on the fullscreen playback
# surface, with no badge, HUD or other layer over the video. Fullscreen visits
# activate the lab and change Spaces. Arrange a free built-in display, fix
# brightness and leave the pointer alone for the whole series.
#
#   LUMADECK_BENCHMARK=1 Experiments/Presentation/spacing.sh [profile] [clip] [arms]
#
# Defaults: live5994 repeat30 "immediate hold-small hold-all dense timed16 timed17 timed18".
# Arms: immediate, hold-small, hold-all, dense, timedK (K in whole ms, 1 to 33).
# Controls: profile steady5994 (regular arrivals), clip motion (every picture new).
#
# One idle preflight and one lock cover the series. Every arm is visited twice
# in mirrored order (A B C ... C B A), so each arm's two visits sit equally far
# from the middle of the series. A visit on live5994 is 2 s of warm-up, 52 s
# measured (3,120 pictures, 1,560 of them new on repeat30) and about 8 s to
# enter and leave fullscreen.
#
# Wall time: 0.5 to 2 min of preflight, then about 1 min a visit.
#   seven default arms, 14 visits   about 16 min
#   "immediate hold-small", 4 visits  about 5 min
#   one arm alone, 2 visits           about 3 min
# steady5994 measures 2,160 pictures a visit, about 45 s each.
#
# Results go to .build/spacing/<UTC time>/: run.log, one picture record per
# visit, and the summary this script prints at the end. Reprint it with
#   python3 -B Experiments/Presentation/spacing.py .build/spacing/<UTC time>
set -euo pipefail
cd "$(dirname "$0")/../.."
test "${LUMADECK_BENCHMARK:-}" = 1
test "$#" -le 3
profile="${1:-live5994}"
clip="${2:-repeat30}"
arms="${3:-immediate hold-small hold-all dense timed16 timed17 timed18}"
case "$profile" in live5994|steady5994) ;; *) exit 2;; esac
case "$clip" in repeat30|motion) ;; *) exit 2;; esac
for arm in $arms; do
    case "$arm" in
      immediate|hold-small|hold-all|dense) ;;
      timed[1-9]|timed[12][0-9]|timed3[0-3]) ;;
      *) echo "Unknown arm $arm" >&2; exit 2 ;;
    esac
done
test -n "$arms"
Experiments/Presentation/run.sh build Playback arrival "$profile"
.build/presentation/present test
python3 -B Experiments/Presentation/spacing.py --test
test -s .build/repeat30.hevc || python3 Scripts/fixture.py .build/repeat30.hevc --repeat30
test -s .build/motion.hevc || python3 Scripts/fixture.py .build/motion.hevc --motion
out=".build/spacing/$(date -u +%Y%m%dT%H%M%SZ)"
mkdir -p "$out"
shasum -a 256 ".build/$clip.hevc" | tee "$out/clip.sha256"
# Nothing may draw over the video, and no verification-only stall.
unset MTL_HUD_ENABLED LUMADECK_LAB_HANDOFF
exec Scripts/idle-gate.swift -- /bin/bash -euc '
    out="$1"; profile="$2"; clip="$3"; shift 3
    n=0
    visit() {
        if pgrep -x "LumaDeck|PS5 Remote|chiaki|chiaki-ng" >/dev/null; then
            echo "Playback client opened. Stopping display trials." >&2
            exit 3
        fi
        quality=Playback; schedule=arrival; ms=12
        case "$1" in
          hold-small|hold-all) schedule="$1"; ms=12.5 ;;
          dense) quality=Advanced ;;
          timed*) schedule=timed; ms="${1#timed}" ;;
        esac
        n=$((n + 1))
        record="$(printf "%02d" "$n")-$1.csv"
        echo "visit $n of $total: $1" >&2
        echo "visit $n $1 $record" >>"$out/run.log"
        LUMADECK_LAB_SURFACE=fullscreen LUMADECK_LAB_ACTIVITY=playback LUMADECK_LAB_BADGE=0 \
            LUMADECK_LAB_RECORD="$out/$record" \
            .build/presentation/present bench "$quality" "$schedule" ".build/$clip.hevc" "$profile" "$ms" >>"$out/run.log"
    }
    total=$((2 * $#))
    reversed=""
    for arm in "$@"; do visit "$arm"; reversed="$arm $reversed"; done
    for arm in $reversed; do visit "$arm"; done
    python3 -B Experiments/Presentation/spacing.py "$out" | tee "$out/summary.txt"
    echo "Series saved in $out" >&2
' spacing "$out" "$profile" "$clip" $arms
