#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
mode="${1:-check}"
case "$mode" in build|check|verify|check-cost|cost) ;; *) exit 2;; esac
if [[ $# -gt 0 ]]; then shift; fi
lab=Experiments/Parity
dst=.build/parity
src=Sources/LumaDeck
mkdir -p "$dst"
test "$(pkg-config --modversion libplacebo)" = 7.387.0
Scripts/neural.sh
cp -R "$src/Resources/Neural" "$src/Resources/Video.metal" "$dst/"
xcrun clang -std=c11 -O2 -Wall -Wextra -Werror $(pkg-config --cflags libplacebo) -c "$lab/HQ.c" -o "$dst/HQ.o"
xcrun swiftc -O -D LUMADECK_LAB -swift-version 5 -target arm64-apple-macosx27.2 \
    "$src/Contracts.swift" "$src"/Video/*.swift "$src"/Rendering/*.swift \
    Experiments/Pipeline/Truth.swift "$lab/Cost.swift" "$lab/main.swift" -import-objc-header "$lab/HQ.h" \
    "$dst/HQ.o" $(pkg-config --libs libplacebo) -o "$dst/compare"
if [[ "$mode" = build ]]; then exit 0; fi
if pgrep -x 'LumaDeck|PS5 Remote|chiaki|chiaki-ng' >/dev/null; then echo "Playback client is running" >&2; exit 1; fi
export VK_DRIVER_FILES="${VK_DRIVER_FILES:-/opt/homebrew/etc/vulkan/icd.d/MoltenVK_icd.json}"
if [[ "$mode" = cost || "$mode" = check-cost ]]; then
    test "$#" -le 1
    case "${1:-reference}" in fixture|motion|reference) ;; *) exit 2 ;; esac
    if [[ "$mode" = check-cost ]]; then exec "$dst/compare" --check-cost "${1:-reference}"; fi
    test "${LUMADECK_BENCHMARK:-}" = 1
    exec Scripts/idle-gate.swift -- "$dst/compare" --cost "${1:-reference}"
fi
if [[ "$mode" = verify ]]; then
    [[ "$#" = 0 || ( "$#" = 1 && "$1" = --fixed-peak ) ]] || exit 2
    exec "$dst/compare" "$@"
fi
exec Scripts/idle-gate.swift -- "$dst/compare" "$@"
