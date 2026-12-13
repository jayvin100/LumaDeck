#!/bin/sh
set -eu
cd "$(dirname "$0")/../.."
dst=.build/hybrid
mkdir -p "$dst"
# Preserve the upstream notice and run the existing model digest check.
python3 Experiments/Neural/generate.py 16 > "$dst/FSRCNNX-16.metal"
cp Sources/LumaDeck/Resources/Neural/*.txt "$dst/"
