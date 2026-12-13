#!/bin/bash
# Stage only. The caller builds the existing Pipeline runner first.
set -euo pipefail
cd "$(dirname "$0")/../.."
src=.build/offscreen
test -x "$src/measure" || { echo 'Run Experiments/Pipeline/run.sh build first.' >&2; exit 1; }
for arm in cooperative-base cooperative cooperative-selective; do
    dst=".build/$arm"
    mkdir -p "$dst/Neural"
    cp "$src"/{measure,Video.metal} "$dst/"
    cp "$src"/Neural/{Changes.metal,FP32-16.metal,NOTICE.txt,gpl-3.0.txt,lgpl-3.0.txt} "$dst/Neural/"
    case "$arm" in
        cooperative-base) python3 Experiments/Neural/generate.py 16 ;;
        cooperative) python3 Experiments/Cooperative/generate.py ;;
        cooperative-selective) python3 Experiments/Cooperative/generate.py --selective ;;
    esac > "$dst/Neural/FSRCNNX-16.metal"
done
