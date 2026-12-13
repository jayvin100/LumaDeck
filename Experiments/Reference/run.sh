#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
mkdir -p .build/reference-work
xcrun swiftc -O Experiments/Reference/main.swift -o .build/reference-work/scene
exec python3 -B Experiments/Reference/encode.py
