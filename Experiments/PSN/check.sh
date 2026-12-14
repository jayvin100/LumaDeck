#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
mkdir -p .build/psn
native=.deps/native
third="$native/third-party"
flags=(-std=gnu11 -Wall -Wextra -Werror -Wl,-dead_strip)
case "${1:-}" in
  sanitize) flags+=(-fsanitize=address,undefined -fno-sanitize-recover=all -O1) ;;
  thread) flags+=(-fsanitize=thread -O1) ;;
  "") ;;
  *) echo "Usage: Experiments/PSN/check.sh [sanitize|thread]" >&2; exit 2 ;;
esac
for check in check control registration devices lifecycle; do
  xcrun clang "${flags[@]}" \
  -ISources/CTransport/include -I.deps/chiaki/lib/include -I"$native/lib/include" -I"$native/lib" \
  -isystem .deps/chiaki/lib/src -I/opt/homebrew/opt/openssl@3/include "Experiments/PSN/$check.c" \
  -isystem .deps/chiaki/third-party/curl/include -isystem /opt/homebrew/opt/json-c/include \
  -isystem /opt/homebrew/opt/miniupnpc/include -isystem /opt/homebrew/opt/libevent/include \
  "$native/lib/libchiaki.a" "$native/lib/libaway.a" \
  "$third/nanopb/libprotobuf-nanopb.a" "$third/libjerasure.a" "$third/libgf_complete.a" "$third/curl/lib/libcurl.a" \
  /opt/homebrew/opt/{json-c/lib/libjson-c,libevent/lib/libevent,miniupnpc/lib/libminiupnpc,opus/lib/libopus,openssl@3/lib/libssl,openssl@3/lib/libcrypto}.a \
  -lz -framework CoreServices -framework SystemConfiguration -framework Security -o ".build/psn/$check"
  ".build/psn/$check"
done
