#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
mode="${1:-verify}"
quality="${2:-Playback}"
schedule="${3:-arrival}"
case "$quality" in Direct|Spatial|Advanced|Playback) ;; *) exit 2;; esac
case "$schedule" in arrival|link) ;; *) exit 2;; esac
case "$mode" in
  verify|build) ;;
  bench|compare) test "${LUMADECK_BENCHMARK:-}" = 1 ;;
  *) exit 2 ;;
esac
test -f .build/fixture.hevc || Scripts/fixture.sh
Scripts/neural.sh
src=Sources/LumaDeck
dst=.build/presentation
mkdir -p "$dst"
cp -R "$src/Resources/Neural" "$src/Resources/Video.metal" "$dst/"
xcrun swiftc -O -D LUMADECK_LAB -swift-version 5 -target arm64-apple-macosx27.2 \
    "$src/Contracts.swift" "$src/Metrics/Timing.swift" "$src"/Video/*.swift \
    "$src"/Rendering/*.swift Experiments/Presentation/*.swift -o "$dst/present"
case "$mode" in
  build) exit 0 ;;
  verify) exec "$dst/present" verify "$quality" "$schedule" .build/fixture.hevc ;;
esac
run_trial() {
    Scripts/idle-gate.swift -- "$dst/present" bench "$1" "$2" .build/fixture.hevc
}
if [[ "$mode" == compare ]]; then
    run_trial "$quality" arrival
    run_trial "$quality" link
    run_trial Advanced arrival
    run_trial Advanced arrival
    run_trial "$quality" link
    run_trial "$quality" arrival
else
    run_trial "$quality" "$schedule"
fi
