#!/bin/bash
# Stage with stage.sh first. Each pair compares one code change under the
# same masking policy. No builds or accuracy readbacks in the timed block.
set -euo pipefail
cd "$(dirname "$0")/../.."
test "${LUMADECK_BENCHMARK:-}" = 1
case "${1:-selective}" in
    dense) quality=Advanced; candidate=cooperative ;;
    selective) quality=Playback; candidate=cooperative-selective ;;
    *) exit 2 ;;
esac
cmp .build/cooperative-base/measure ".build/$candidate/measure"
cmp .build/cooperative-base/Video.metal ".build/$candidate/Video.metal"
cmp .build/cooperative-base/Neural/Changes.metal ".build/$candidate/Neural/Changes.metal"
shasum -a 256 .build/{fixture,motion}.hevc
exec Scripts/idle-gate.swift -- /bin/bash -euc '
    quality="$1"
    candidate="$2"
    visit() {
        if pgrep -x "LumaDeck|PS5 Remote|chiaki|chiaki-ng" >/dev/null; then exit 3; fi
        echo "trial $1 $2"
        ".build/$2/measure" "$quality" ".build/$1.hevc" bench
    }
    for clip in fixture motion; do
        visit "$clip" cooperative-base
        visit "$clip" "$candidate"
        visit "$clip" "$candidate"
        visit "$clip" cooperative-base
    done
' paired "$quality" "$candidate"
