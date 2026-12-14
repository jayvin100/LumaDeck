#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
mode="${1:-verify}"
quality="${2:-Playback}"
schedule="${3:-arrival}"
profile="${4:-steady}"
delay="${5:-12}"
test "$#" -le 5
case "$quality" in Direct|Spatial|Advanced|Playback|Packed|Directional|Hybrid) ;; *) exit 2;; esac
case "$schedule" in arrival|link|target|split|split-target|fresh|minimum|duo|split-duo|split-duo-target|hint|hint120|unsynced|unsynced-duo) ;; *) exit 2;; esac
case "$profile" in steady|jitter|burst|paired|staggered|steady60|steady5994|jitter60|jitter5994) ;; *) exit 2;; esac
case "$delay" in [1-9]|[12][0-9]|3[0-3]|13.5) ;; *) exit 2;; esac
case "$mode" in
  verify|build|test) ;;
  bench|compare) test "${LUMADECK_BENCHMARK:-}" = 1 ;;
  *) exit 2 ;;
esac
src=Sources/LumaDeck
dst=.build/presentation
mkdir -p "$dst"
if [[ "$mode" != test ]]; then
    test -s .build/fixture.hevc || Scripts/fixture.sh
    Scripts/neural.sh
    cp -R "$src/Resources/Neural" "$src/Resources/Video.metal" "$dst/"
fi
xcrun swiftc -O -D LUMADECK_LAB -swift-version 5 -target arm64-apple-macosx27.2 \
    "$src/Contracts.swift" "$src/App/Shell.swift" "$src/Metrics/Timing.swift" "$src/PSN/Authorization.swift" \
    "$src"/Video/*.swift \
    "$src"/Rendering/*.swift Experiments/Presentation/*.swift \
    Experiments/Challengers/Engine.swift Experiments/{Packed/Packed,Directional/Directional,Hybrid/Hybrid}.swift -o "$dst/present"
case "$mode" in
  build) exit 0 ;;
  test) exec "$dst/present" test ;;
  verify) exec "$dst/present" verify "$quality" "$schedule" .build/fixture.hevc "$profile" "$delay" ;;
esac
run_trial() {
    Scripts/idle-gate.swift -- "$dst/present" bench "$1" "$2" .build/fixture.hevc "$profile" "$delay"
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
