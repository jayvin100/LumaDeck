#!/bin/bash
# Requires the offscreen pipeline build and the scrolling fixture.
set -euo pipefail
cd "$(dirname "$0")/../.."
test "${LUMADECK_BENCHMARK:-}" = 1
test -s .build/offscreen/Neural/Strips-16.metal
shasum -a 256 .build/{fixture,motion}.hevc
exec Scripts/idle-gate.swift -- /bin/bash -euc '
    for clip in fixture motion; do
        for arm in Advanced Strips Strips Advanced; do
            if pgrep -x "LumaDeck|PS5 Remote|chiaki|chiaki-ng" >/dev/null; then exit 3; fi
            echo "trial $clip $arm"
            .build/offscreen/measure "$arm" ".build/$clip.hevc" bench
        done
    done
'
