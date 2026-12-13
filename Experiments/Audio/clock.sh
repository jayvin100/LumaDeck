#!/bin/sh
set -eu
cd "$(dirname "$0")/../.."
mkdir -p .build/audio
xcrun clang -std=c11 -O2 -Wall -Wextra -Werror -ISources/CAudio/include \
    Experiments/Audio/clock.c Sources/CAudio/Audio.c -framework AudioToolbox \
    -framework CoreAudio -o .build/audio/clock
exec .build/audio/clock
