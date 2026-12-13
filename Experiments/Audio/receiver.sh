#!/bin/sh
set -eu
cd "$(dirname "$0")/../.."
mkdir -p .build/audio
for check in receiver feedback receive_timing; do
    xcrun clang -std=gnu11 -Wl,-dead_strip -Wall -Wextra -Werror -I.deps/chiaki/lib/src -I.deps/chiaki/lib/include -I.deps/native/lib/include \
        -I/opt/homebrew/opt/openssl@3/include "Experiments/Audio/$check.c" .deps/native/lib/libchiaki.a \
        -o ".build/audio/$check"
    ".build/audio/$check"
done
