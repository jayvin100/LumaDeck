#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
test "${LUMADECK_BENCHMARK:-}" = 1
test -s .build/motion.hevc || python3 Scripts/fixture.py .build/motion.hevc --motion
Experiments/Pipeline/run.sh appearance Cubic
.build/offscreen/measure Cubic .build/motion.hevc appearance
exec Scripts/idle-gate.swift -- /bin/bash -ec '
    for test in "fixture Advanced" "fixture Cubic" "motion Cubic" "motion Advanced" \
                "motion Advanced" "motion Cubic" "fixture Cubic" "fixture Advanced"; do
        read -r clip engine <<< "$test"
        echo "trial $test"
        .build/offscreen/measure "$engine" ".build/$clip.hevc" bench
    done'
