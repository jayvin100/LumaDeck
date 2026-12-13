#!/bin/bash
# One gated, counterbalanced offscreen comparison. No console, UI or app launch.
set -euo pipefail
cd "$(dirname "$0")/../.."
test "${LUMADECK_BENCHMARK:-}" = 1
Scripts/fixture.sh
python3 Scripts/fixture.py .build/motion.hevc --motion
Experiments/Pipeline/run.sh exact Playback
.build/offscreen/measure Playback .build/motion.hevc exact
dir=.build/paired/winograd
mkdir -p "$dir/Neural"
cp .build/offscreen/measure .build/offscreen/Video.metal "$dir/"
python3 Experiments/Dense/generate.py 16 > "$dir/Neural/FSRCNNX-16.metal"
exec Scripts/idle-gate.swift -- /bin/bash -ec '
for test in "fixture Advanced" "fixture Playback" "motion Playback" "motion Advanced" \
            "motion Winograd" "fixture Winograd" "fixture Winograd" "motion Winograd" \
            "motion Advanced" "motion Playback" "fixture Playback" "fixture Advanced"; do
    read -r clip algorithm <<< "$test"
    echo "trial $test"
    runner=.build/offscreen/measure
    if [[ "$algorithm" == Winograd ]]; then
        runner=.build/paired/winograd/measure
        algorithm=Advanced
    fi
    "$runner" "$algorithm" ".build/$clip.hevc" bench
done'
