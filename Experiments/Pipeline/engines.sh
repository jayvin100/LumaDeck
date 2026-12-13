#!/bin/bash
# Whole offscreen paths, in forward and reverse order. Comparisons are untimed.
set -euo pipefail
cd "$(dirname "$0")/../.."
test "${LUMADECK_BENCHMARK:-}" = 1
test -f .build/motion.hevc || python3 Scripts/fixture.py .build/motion.hevc --motion
Experiments/Pipeline/run.sh appearance Playback
.build/offscreen/measure Playback .build/motion.hevc appearance
for clip in fixture motion; do
    for engine in MetalFX Direct; do
        echo "appearance $clip $engine"
        .build/offscreen/measure "$engine" ".build/$clip.hevc" appearance
    done
done
exec Scripts/idle-gate.swift -- /bin/bash -ec '
    for test in "fixture Advanced" "fixture Playback" "fixture Direct" "fixture MetalFX" \
                "motion MetalFX" "motion Direct" "motion Playback" "motion Advanced" \
                "motion Advanced" "motion Playback" "motion Direct" "motion MetalFX" \
                "fixture MetalFX" "fixture Direct" "fixture Playback" "fixture Advanced"; do
        read -r clip engine <<< "$test"
        echo "trial $test"
        .build/offscreen/measure "$engine" ".build/$clip.hevc" bench
    done'
