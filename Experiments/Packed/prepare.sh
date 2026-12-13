#!/bin/sh
set -eu
cd "$(dirname "$0")/../.."
exec .build/learning/bin/python3 Experiments/Packed/train.py "$@"
