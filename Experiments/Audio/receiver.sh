#!/bin/sh
set -eu
cd "$(dirname "$0")/../.."
mkdir -p .build/audio
xcrun clang -std=gnu11 -Wl,-dead_strip -Wall -Wextra -Werror -I.deps/chiaki/lib/include -I.deps/native/lib/include \
    -I/opt/homebrew/opt/openssl@3/include Experiments/Audio/receiver.c .deps/native/lib/libchiaki.a \
    -o .build/audio/receiver
exec .build/audio/receiver
