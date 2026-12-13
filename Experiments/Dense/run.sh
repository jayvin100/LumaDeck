#!/bin/bash
# The generated shaders stay in the offline bundle directories.
set -euo pipefail
cd "$(dirname "$0")/../.."
mode="${1:-verify}"
case "$mode" in
    verify|accuracy) ;;
    bench) test "${LUMADECK_BENCHMARK:-}" = 1 ;;
    *) exit 2 ;;
esac

Scripts/fixture.sh
python3 Scripts/fixture.py .build/motion.hevc --motion
Experiments/Pipeline/run.sh exact Playback
.build/offscreen/measure Playback .build/motion.hevc exact

dst=.build/paired
mkdir -p "$dst"
xcrun swiftc -O -swift-version 5 -target arm64-apple-macosx27.2 \
    Sources/LumaDeck/Rendering/NeuralScaler.swift Experiments/Neural/main.swift -o "$dst/probe"
for variant in hybrid four-float; do
    dir="$dst/$variant"
    mkdir -p "$dir/Neural"
    cp .build/offscreen/{measure,Video.metal} "$dst/probe" "$dir/"
    cp .build/offscreen/Neural/{Changes.metal,FP32-16.metal} "$dir/Neural/"
    if [[ "$variant" == hybrid ]]; then
        python3 Experiments/Dense/generate.py 16 > "$dir/Neural/FSRCNNX-16.metal"
    else
        python3 Experiments/Dense/four.py --float > "$dir/Neural/FSRCNNX-16.metal"
    fi
    "$dir/probe" verify 16 "$variant" "$dir"
    for pattern in texture ramp impulse checker flat8; do
        python3 Experiments/Neural/verify.py 16 "$dir/$variant-$pattern.f16" "$pattern"
    done
    for clip in fixture motion; do
        echo "Exact $variant $clip"
        "$dir/measure" Playback ".build/$clip.hevc" exact
    done
done
if [[ "$mode" == accuracy ]]; then
    for algorithm in offscreen paired/hybrid paired/four-float; do
        for clip in fixture motion; do
            echo "Accuracy $algorithm $clip"
            ".build/$algorithm/measure" Playback ".build/$clip.hevc" accuracy
        done
    done
elif [[ "$mode" == bench ]]; then
    exec Scripts/idle-gate.swift -- /bin/bash -ec '
        for test in "fixture Advanced" "fixture hybrid" "fixture four-float" \
                    "motion four-float" "motion hybrid" "motion Advanced" \
                    "motion Advanced" "motion hybrid" "motion four-float" \
                    "fixture four-float" "fixture hybrid" "fixture Advanced"; do
            read -r clip algorithm <<< "$test"
            echo "trial $test"
            if [[ "$algorithm" == Advanced ]]; then
                .build/offscreen/measure Advanced ".build/$clip.hevc" bench
            else
                ".build/paired/$algorithm/measure" Playback ".build/$clip.hevc" bench
            fi
        done'
fi
