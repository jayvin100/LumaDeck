#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
mode="${1:-check}"
case "$mode" in build|check|verify) ;; *) exit 2;; esac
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
    Experiments/Pipeline/Truth.swift "$lab/main.swift" -import-objc-header "$lab/HQ.h" \
    "$dst/HQ.o" $(pkg-config --libs libplacebo) -o "$dst/compare"
if [[ "$mode" = build ]]; then exit 0; fi
if pgrep -x 'LumaDeck|PS5 Remote|chiaki|chiaki-ng' >/dev/null; then echo "Playback client is running" >&2; exit 1; fi
export VK_DRIVER_FILES="${VK_DRIVER_FILES:-/opt/homebrew/etc/vulkan/icd.d/MoltenVK_icd.json}"
if [[ "$mode" = verify ]]; then exec "$dst/compare" "$@"; fi
exec Scripts/idle-gate.swift -- "$dst/compare" "$@"
