#!/bin/bash
# Offline only. The fullscreen visits activate the lab and change Spaces.
set -euo pipefail
cd "$(dirname "$0")/../.."
test "${LUMADECK_BENCHMARK:-}" = 1
test "$#" -le 2
profile="${1:-steady5994}"
clip="${2:-motion}"
case "$clip" in fixture|motion) ;; *) exit 2;; esac
Experiments/Presentation/run.sh build Playback arrival "$profile"
if [[ "$clip" == motion && ! -s .build/motion.hevc ]]; then
    python3 Scripts/fixture.py .build/motion.hevc --motion
fi
shasum -a 256 ".build/$clip.hevc"
exec Scripts/idle-gate.swift -- /bin/bash -euc '
    profile="$1"
    source="$2"
    visit() {
        if pgrep -x "LumaDeck|PS5 Remote|chiaki|chiaki-ng" >/dev/null; then
            echo "Playback client opened. Stopping display trials." >&2
            exit 3
        fi
        LUMADECK_LAB_SURFACE="$1" LUMADECK_LAB_ACTIVITY="$2" LUMADECK_LAB_BADGE=0 \
            .build/presentation/present bench Playback arrival "$source" "$profile"
    }
    visit borderless critical
    visit fullscreen playback
    visit fullscreen critical
    visit borderless playback
    visit borderless playback
    visit fullscreen critical
    visit fullscreen playback
    visit borderless critical
' surfaces "$profile" ".build/$clip.hevc"
