#!/bin/sh
set -eu
cd "$(dirname "$0")/../.."
mkdir -p .build/audio
source=Sources/CAudio/Audio.c
if [ "$#" -eq 2 ] && [ "$1" = --report-only ]; then
    source="$2"
    set -- -DREPORT_ONLY
elif [ "$#" -ne 0 ]; then
    echo "Usage: $0 [--report-only path-to-baseline.c]" >&2
    exit 2
fi
xcrun clang "$@" -std=c11 -O2 -Wall -Wextra -Werror -ISources/CAudio/include \
    Experiments/Audio/check.c "$source" -framework AudioToolbox \
    -framework CoreAudio -o .build/audio/check
exec .build/audio/check
