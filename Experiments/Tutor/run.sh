#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
dir=.build/tutor
mkdir -p "$dir/Neural"
test -x .build/learning/bin/python3 || python3 -m venv .build/learning
.build/learning/bin/python3 -m pip install --disable-pip-version-check --only-binary=:all: -r Experiments/Tutor/requirements.txt
Scripts/neural.sh
cp Sources/LumaDeck/Resources/Neural/FSRCNNX-16.metal "$dir/Neural/"
.build/learning/bin/python3 Experiments/Tutor/samples.py
xcrun swiftc -O -swift-version 5 -target arm64-apple-macosx27.2 \
    Sources/LumaDeck/Rendering/NeuralScaler.swift Experiments/Tutor/main.swift -o "$dir/teach"
"$dir/teach"
