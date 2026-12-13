#!/bin/bash
# Reproducible app-independent trials. All inputs and outputs are synthetic.
set -euo pipefail
cd "$(dirname "$0")/../.."
mode="${1:-verify}"
case "$mode" in
    prepare)
        Experiments/Tutor/run.sh
        Experiments/Directional/prepare.sh
        Experiments/Packed/prepare.sh
        Experiments/Hybrid/prepare.sh
        Experiments/Reference/run.sh
        test -s .build/motion.hevc || python3 Scripts/fixture.py .build/motion.hevc --motion
        Experiments/Pipeline/run.sh build
        Experiments/Presentation/run.sh build
        exit 0 ;;
    verify|truth|appearance) ;;
    bench) test "${LUMADECK_BENCHMARK:-}" = 1 ;;
    *) exit 2 ;;
esac
test -x .build/offscreen/measure
test -s .build/packed/weights.f16
test -s .build/directional/filters.f16
test -s .build/hybrid/FSRCNNX-16.metal
test -s .build/reference.hevc
if [[ "$mode" == verify ]]; then
    Experiments/Packed/check.sh
    Experiments/Hybrid/check.sh
    for clip in fixture motion reference; do
        .build/offscreen/measure Playback ".build/$clip.hevc" exact
        for engine in Directional Packed Hybrid; do
            .build/offscreen/measure "$engine" ".build/$clip.hevc" verify
        done
    done
elif [[ "$mode" == truth ]]; then
    for engine in Advanced Playback Directional Packed Hybrid Cubic MetalFX Direct; do
        echo "score $engine"
        .build/offscreen/measure "$engine" .build/reference.hevc truth
    done
elif [[ "$mode" == appearance ]]; then
    for clip in fixture motion reference; do
        for engine in Directional Packed Hybrid; do
            echo "pair $clip $engine"
            .build/offscreen/measure "$engine" ".build/$clip.hevc" appearance
        done
    done
else
    clip="${2:-motion}"
    case "$clip" in fixture|motion|reference) ;; *) exit 2 ;; esac
    # Each input gets a fresh preflight. A balanced pair of visits retains
    # fixed content and no other work is launched during the measurement.
    exec Scripts/idle-gate.swift -- /bin/bash -ec '
        for engine in Advanced Playback Directional Packed Hybrid Hybrid Packed Directional Playback Advanced; do
            echo "trial $1 $engine"
            .build/offscreen/measure "$engine" ".build/$1.hevc" bench
        done' comparison "$clip"
fi
