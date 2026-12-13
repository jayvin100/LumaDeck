#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
lab=Experiments/Neural
resources=Sources/LumaDeck/Resources/Neural
mode=${1:-generate}
case "$mode" in
    generate|verify) ;;
    bench)
        if [ "${LUMADECK_BENCHMARK:-}" != 1 ]; then
            echo 'Check idle, power, display and thermal conditions first. Set LUMADECK_BENCHMARK=1 only for a serialized run.' >&2
            exit 2
        fi ;;
    *) echo 'Usage: Scripts/neural.sh [generate|verify|bench]' >&2; exit 2 ;;
esac
tmp=$(mktemp -d "${TMPDIR:-/tmp}/lumadeck-neural.XXXXXXXX")
trap 'rm -rf "$tmp"' EXIT
mkdir "$tmp/Neural"
for channels in 8 16; do
    file="FSRCNNX-$channels.metal"
    python3 "$lab/generate.py" "$channels" > "$tmp/Neural/$file"
    if [ "$mode" = generate ] && ! cmp -s "$tmp/Neural/$file" "$resources/$file"; then
        mv "$tmp/Neural/$file" "$resources/$file"
    fi
done
if [ "$mode" = generate ]; then exit 0; fi

# Keep the CLI's resource bundle separate from the app's release shaders.
python3 "$lab/generate.py" 16 --float > "$tmp/float.metal"
xcrun swiftc -O -swift-version 5 -target arm64-apple-macosx26.0 \
    Sources/LumaDeck/Rendering/NeuralScaler.swift "$lab/main.swift" -o "$tmp/probe"
run() {
    if [ "$mode" = bench ]; then
        Scripts/idle-gate.swift -- "$tmp/probe" "$mode" "$1" "$2" "$tmp"
    else
        "$tmp/probe" "$mode" "$1" "$2" "$tmp"
    fi
    if [ "$mode" = verify ]; then
        for pattern in texture ramp impulse checker flat8; do
            python3 "$lab/verify.py" "$1" "$tmp/$2-$pattern.f16" "$pattern"
        done
    fi
}
run 8 spatial
run 16 advanced
mv "$tmp/float.metal" "$tmp/Neural/FSRCNNX-16.metal"
run 16 float
