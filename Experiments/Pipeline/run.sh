#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
mode="${1:-verify}"
quality="${2:-Direct}"
case "$quality" in Direct|Spatial|Advanced) ;; *) exit 2;; esac
case "$mode" in verify) ;; bench) test "${LUMADECK_BENCHMARK:-}" = 1;; *) exit 2;; esac
dst=.build/offscreen
mkdir -p "$dst"
test -f .build/fixture.hevc || Scripts/fixture.sh
Scripts/neural.sh
src=Sources/LumaDeck
cp -R "$src/Resources/Neural" "$src/Resources/Video.metal" "$dst/"
xcrun swiftc -O -swift-version 5 -target arm64-apple-macosx27.2 \
    "$src/Contracts.swift" "$src/Metrics/Timing.swift" "$src"/Video/*.swift \
    "$src"/Rendering/*.swift Experiments/Pipeline/main.swift -o "$dst/measure"
if [[ "$mode" = bench ]]; then
    exec Scripts/idle-gate.swift -- "$dst/measure" "$quality" .build/fixture.hevc bench
fi
exec "$dst/measure" "$quality" .build/fixture.hevc verify
