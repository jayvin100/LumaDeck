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
case "$schedule" in arrival|link|target|split|split-target|fresh|minimum|duo|split-duo|split-duo-target|hint|hint120|unsynced|unsynced-duo|hold-small|hold-all|timed) ;; *) exit 2;; esac
case "$profile" in steady|jitter|burst|paired|staggered|steady60|steady5994|jitter60|jitter5994|live5994) ;; *) exit 2;; esac
case "$delay" in [1-9]|[12][0-9]|3[0-3]|12.5|13.5) ;; *) exit 2;; esac
# The mixed fixture unless LUMADECK_LAB_CLIP names another generated clip.
clip="${LUMADECK_LAB_CLIP:-fixture}"
case "$clip" in fixture|motion|repeat30|reference) ;; *) exit 2;; esac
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
    case "$clip" in
      motion|repeat30) test -s ".build/$clip.hevc" || python3 Scripts/fixture.py ".build/$clip.hevc" "--$clip" ;;
      reference) test -s .build/reference.hevc ;;
    esac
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
  verify) exec "$dst/present" verify "$quality" "$schedule" ".build/$clip.hevc" "$profile" "$delay" ;;
esac
run_trial() {
    Scripts/idle-gate.swift -- "$dst/present" bench "$1" "$2" ".build/$clip.hevc" "$profile" "$delay"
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
