#!/bin/bash
# One preflight and an uninterrupted lock across both clips, as in paired.sh.
set -euo pipefail
cd "$(dirname "$0")/../.."
test "${LUMADECK_BENCHMARK:-}" = 1
test "$#" -le 5
profile="${1:-jitter}"
candidate="${2:-target}"
delay="${3:-12}"
quality="${4:-Playback}"
first="${5:-fixture}"
case "$first" in fixture|reference) ;; *) exit 2;; esac
case "$candidate" in link|target|split|split-target|fresh|minimum|duo|split-duo|split-duo-target|hint|hint120|unsynced|unsynced-duo) ;; *) exit 2;; esac
Experiments/Presentation/run.sh build "$quality" "$candidate" "$profile" "$delay"
test -s .build/motion.hevc || python3 Scripts/fixture.py .build/motion.hevc --motion
shasum -a 256 ".build/$first.hevc" .build/motion.hevc
exec Scripts/idle-gate.swift -- /bin/bash -euc '
    trial() {
        if pgrep -x "LumaDeck|PS5 Remote|chiaki|chiaki-ng" >/dev/null; then exit 3; fi
        echo "trial $1 $quality $2 $profile"
        .build/presentation/present bench "$quality" "$2" ".build/$1.hevc" "$profile" "$delay"
    }
    profile="$1"
    candidate="$2"
    delay="$3"
    quality="$4"
    first="$5"
    trial "$first" arrival
    trial "$first" "$candidate"
    trial motion "$candidate"
    trial motion arrival
    trial motion arrival
    trial motion "$candidate"
    trial "$first" "$candidate"
    trial "$first" arrival
' schedule "$profile" "$candidate" "$delay" "$quality" "$first"
