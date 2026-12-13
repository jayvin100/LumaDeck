#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
mode="${1:-verify}"
quality="${2:-Playback}"
case "$quality" in Direct|Spatial|Advanced|Playback|MetalFX|Cubic|Packed|Directional|Hybrid|Strips) ;; *) exit 2;; esac
case "$mode" in build|verify|accuracy|appearance|truth) ;; exact) [[ "$quality" == Playback || "$quality" == Strips ]];; bench) test "${LUMADECK_BENCHMARK:-}" = 1;; *) exit 2;; esac
dst=.build/offscreen
mkdir -p "$dst"
test -f .build/fixture.hevc || Scripts/fixture.sh
Scripts/neural.sh
src=Sources/LumaDeck
cp -R "$src/Resources/Neural" "$src/Resources/Video.metal" Experiments/Pipeline/Cubic.metal "$dst/"
python3 Experiments/Neural/generate.py 16 --float > "$dst/Neural/FP32-16.metal"
python3 Experiments/Neural/generate.py 16 --strips > "$dst/Neural/Strips-16.metal"
xcrun swiftc -O -D LUMADECK_LAB -D LUMADECK_STRIPS -swift-version 5 -target arm64-apple-macosx27.2 \
    "$src/Contracts.swift" "$src/Metrics/Timing.swift" "$src"/Video/*.swift \
    "$src"/Rendering/*.swift Experiments/Pipeline/*.swift \
    Experiments/Strips/Strips.swift Experiments/Challengers/Engine.swift Experiments/{Packed/Packed,Directional/Directional,Hybrid/Hybrid}.swift -o "$dst/measure"
if [[ "$mode" = build ]]; then exit 0; fi
if [[ "$mode" = truth ]]; then
    exec "$dst/measure" "$quality" .build/reference.hevc truth
fi
if [[ "$mode" = bench ]]; then
    exec Scripts/idle-gate.swift -- "$dst/measure" "$quality" .build/fixture.hevc bench
fi
exec "$dst/measure" "$quality" .build/fixture.hevc "$mode"
