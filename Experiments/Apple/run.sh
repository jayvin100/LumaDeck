#!/bin/sh
set -eu
cd "$(dirname "$0")"
lab="$(cd ../.. && pwd -P)/.build/apple-lab"
mode=${1:-verify}
channels=${2:-16}
units=${3:-all}
precision=${4:-fp16}
case "$mode" in
    probe|verify|plan|fx) ;;
    bench-ml|bench-fx)
        if [ "${LUMADECK_BENCHMARK:-}" != 1 ]; then
            echo "Confirm serialized, fixed-brightness conditions before enabling benchmarks." >&2
            exit 2
        fi ;;
    *) echo "Usage: run.sh [probe|verify|plan|fx|bench-ml|bench-fx] [8|16] [cpu|cpu-ane|cpu-gpu|all] [fp16|fp32]" >&2; exit 2 ;;
esac
case "$channels" in 8|16) ;; *) exit 2 ;; esac
case "$units" in cpu|cpu-ane|cpu-gpu|all) ;; *) exit 2 ;; esac
case "$precision" in fp16|fp32) ;; *) exit 2 ;; esac
mkdir -p "$lab/tmp"
TMPDIR="$lab/tmp" xcrun swiftc -O -swift-version 5 -target arm64-apple-macosx26.0 \
    -module-cache-path "$lab/pcm" Lab.swift Core.swift Spatial.swift -o "$lab/apple-lab"

compile_model() {
    model="$lab/fsrcnnx-$1-$2-$3"
    size="$3"
    set -- "$1" "$model.mlmodel" --weights "$2"
    if [ "$size" = full ]; then set -- "$@" --full; fi
    python3 convert.py "$@"
    TMPDIR="$lab/tmp" xcrun coremlcompiler compile "$model.mlmodel" "$lab" \
        --platform macOS --deployment-target 26.0 > /dev/null
}

case "$mode" in
    probe|fx) "$lab/apple-lab" "$mode" ;;
    verify)
        "$lab/apple-lab" probe
        "$lab/apple-lab" fx
        for width in 8 16; do
            for weights in fp16 fp32; do
                compile_model "$width" "$weights" small
                for unit in cpu cpu-ane cpu-gpu all; do
                    file="$model-$unit.f16"
                    "$lab/apple-lab" verify "$model.mlmodelc" "$unit" "$file"
                    python3 ../Neural/verify.py "$width" "$file"
                done
            done
        done ;;
    plan|bench-ml)
        compile_model "$channels" "$precision" full
        if [ "$mode" = plan ]; then
            "$lab/apple-lab" plan "$model.mlmodelc" "$units" /dev/null
        else
            ../../Scripts/idle-gate.swift -- "$lab/apple-lab" bench-ml "$model.mlmodelc" "$units" /dev/null
        fi ;;
    bench-fx) ../../Scripts/idle-gate.swift -- "$lab/apple-lab" bench-fx ;;
esac
