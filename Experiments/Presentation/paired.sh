#!/bin/bash
# Short balanced screen test, one gated serial run. No session or app launch.
set -euo pipefail
cd "$(dirname "$0")/../.."
test "${LUMADECK_BENCHMARK:-}" = 1
test -s .build/motion.hevc || python3 Scripts/fixture.py .build/motion.hevc --motion
Experiments/Presentation/run.sh build
exec Scripts/idle-gate.swift -- /bin/bash -ec '
    for test in "fixture Advanced" "fixture Playback" "motion Playback" "motion Advanced" \
                "motion Advanced" "motion Playback" "fixture Playback" "fixture Advanced"; do
        read -r clip engine <<< "$test"
        echo "trial $test"
        .build/presentation/present bench "$engine" arrival ".build/$clip.hevc"
    done'
