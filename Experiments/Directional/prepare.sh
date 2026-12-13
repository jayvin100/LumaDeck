#!/bin/sh
set -eu
cd "$(dirname "$0")/../.."
case "${1:-}" in ''|--self-test) ;; *) echo 'Usage: prepare.sh [--self-test]' >&2; exit 2;; esac
out=.build/directional
mkdir -p "$out"
xcrun clang++ -std=c++17 -O3 -Wall -Wextra -ffp-contract=off Experiments/Directional/train.cpp -o "$out/train"
"$out/train" "$@"
