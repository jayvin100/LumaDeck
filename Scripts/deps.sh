#!/bin/bash
# Rebuild the communication boundary from immutable Git objects, never a working tree.
set -euo pipefail
cd "$(dirname "$0")/.."
root="$PWD/.deps"
src="$root/chiaki"
out="$root/native"
rev=f30da0aaeb96fc0026cc03683153f682352e7d7c
mkdir -p "$root"
export PATH="/opt/homebrew/opt/protobuf@29/bin:/opt/homebrew/bin:$PATH"
export PKG_CONFIG_PATH="/opt/homebrew/opt/openssl@3/lib/pkgconfig:${PKG_CONFIG_PATH:-}"
test "$(uname -m)" = arm64
for spec in opus:1.6.1 miniupnpc:2.3.5 json-c:0.19 libevent:2.1.13_1 openssl@3:3.5.10 protobuf@29:29.6_2; do
  opt="/opt/homebrew/opt/${spec%:*}"
  if [[ "$(basename "$(readlink "$opt" || true)")" != "${spec#*:}" ]]; then
    echo "Expected $spec in $opt. Recheck ABI and update the version lock before building." >&2
    exit 1
  fi
done
if [[ "$(cat "$root/pin" 2>/dev/null || true)" != "$rev" ]]; then
  temp="$(mktemp -d "$root/export.XXXXXX")"
  sourceDir="${CHIAKI_SOURCE:-}"
  parts=(third-party/{curl,gf-complete,jerasure,nanopb})
  if [[ -z "$sourceDir" ]]; then
    sourceDir="$temp/pinned"
    git init -q "$sourceDir"
    git -C "$sourceDir" fetch --depth=1 https://github.com/chiaki-ng/chiaki-ng.git "$rev"
    git -C "$sourceDir" checkout -q --detach "$rev"
    git -C "$sourceDir" submodule update --init --depth=1 -- "${parts[@]}"
  fi
  mkdir -p "$temp/export"
  git -C "$sourceDir" archive "$rev" CMakeLists.txt cmake lib third-party/CMakeLists.txt COPYING LICENSES | tar xf - -C "$temp/export"
  for path in "${parts[@]}"; do
    expected="$(git -C "$sourceDir" rev-parse "$rev:$path")"
    mkdir -p "$temp/export/$path"
    git -C "$sourceDir/$path" archive "$expected" | tar xf - -C "$temp/export/$path"
  done
  rm -rf "$src" "$out"
  mv "$temp/export" "$src"
  rm -rf "$temp"
  echo "$rev" > "$root/pin"
fi
# Local change to f30da0a (2026-12-13). Join the congestion worker before
# closing Takion if a connection is cancelled during the handshake.
file="$src/lib/src/streamconnection.c"
if grep -q 'CHECK_STOP(close_takion);' "$file"; then
  test "$(grep -c 'CHECK_STOP(close_takion);' "$file")" = 1
  sed -i '' 's/CHECK_STOP(close_takion);/CHECK_STOP(err_congestion_control); \/\* LumaDeck 2026-12-13: join before close *\//' "$file"
fi
grep -q 'CHECK_STOP(err_congestion_control); .*LumaDeck' "$file"
# Apply recovery before concealment in the isolated export only. Check
# both byte digests so an upstream change or partial patch fails closed.
receiver="$src/lib/src/audioreceiver.c"
before=2935faab36b090b7d0fa79fc4c431d91ec7fd002775ffa40627c95f21d508f02
after=06c5e9258591448a4aa9f287f279bb818374ad5cfb2e4b5705a82ec3c662d864
if [[ "$(shasum -a 256 "$receiver" | cut -d' ' -f1)" = "$before" ]]; then
  temporary="$(mktemp "$root/audio.XXXXXX")"
  patch -s -f -o "$temporary" "$receiver" < Scripts/audio-recovery.patch
  test "$(shasum -a 256 "$temporary" | cut -d' ' -f1)" = "$after"
  mv "$temporary" "$receiver"
fi
# Build 11 extends the recovery-patched export. Hash the complete input
# and output manifests, including relative paths. Patch a staging copy so
# a failed hunk or digest check leaves the cached sources unchanged.
feedback_files=(lib/include/chiaki/packetstats.h lib/src/{packetstats,audioreceiver,takion}.c)
feedback_header=lib/src/takion_rcvbuf.h
feedback_before=8ef9315249246dfbb51d8224cd6a8bcb1e76d9b0b35988ba3ef813a1a3045af7
feedback_after=bd1022bd2a655d92e88f41627c3e60887d3c6574e0b0ec26d61d6bde00445529
feedback_digest() {
  local dir="$1"
  shift
  (cd "$dir" && shasum -a 256 "${feedback_files[@]}" "$@" | shasum -a 256 | cut -d' ' -f1)
}
if [[ ! -e "$src/$feedback_header" ]]; then
  test "$(feedback_digest "$src")" = "$feedback_before"
  stage="$(mktemp -d "$root/feedback.XXXXXX")"
  trap 'rm -rf "$stage"' EXIT
  mkdir -p "$stage/lib/include/chiaki" "$stage/lib/src"
  for path in "${feedback_files[@]}"; do cp "$src/$path" "$stage/$path"; done
  patch -s -f -d "$stage" -p1 < Scripts/transport-feedback.patch
  test "$(feedback_digest "$stage" "$feedback_header")" = "$feedback_after"
  for path in "${feedback_files[@]}" "$feedback_header"; do mv "$stage/$path" "$src/$path"; done
  rm -rf "$stage"
  trap - EXIT
fi
# Build 12, 2026-12-13. Keep receiver observations inside the private
# export. The previous patch and this patch both change takion.c.
timing_files=(lib/src/{takion,videoreceiver,streamconnection}.c)
timing_header=lib/include/chiaki/ld_timing.h
timing_before=7cc533ddeca165cacd1b65190d4cfae383a6d098e3ab74b51dc04424711f2d32
timing_after=e2fedce1554bf32aef9805588ac26ff0b0b27ad0158970995f17bc9fcb644020
timing_digest() {
  local dir="$1"
  shift
  (cd "$dir" && shasum -a 256 "${timing_files[@]}" "$@" | shasum -a 256 | cut -d' ' -f1)
}
if [[ ! -e "$src/$timing_header" ]]; then
  test "$(feedback_digest "$src" "$feedback_header")" = "$feedback_after"
  test "$(timing_digest "$src")" = "$timing_before"
  stage="$(mktemp -d "$root/timing.XXXXXX")"
  trap 'rm -rf "$stage"' EXIT
  mkdir -p "$stage/lib/include/chiaki" "$stage/lib/src"
  for path in "${timing_files[@]}"; do cp "$src/$path" "$stage/$path"; done
  patch -s -f -d "$stage" -p1 < Scripts/receive-timing.patch
  test "$(timing_digest "$stage" "$timing_header")" = "$timing_after"
  for path in "${timing_files[@]}" "$timing_header"; do mv "$stage/$path" "$src/$path"; done
  rm -rf "$stage"
  trap - EXIT
fi
# Build 13. A paired console may use private sockets for the app-only
# WireGuard connection. Verify the combined inputs on every cache hit.
away_files=(lib/include/chiaki/{session,takion}.h lib/src/{session,ctrl,senkusha,streamconnection,takion,videoreceiver}.c
            lib/include/chiaki/{ld_timing,packetstats}.h lib/src/{packetstats.c,audioreceiver.c,takion_rcvbuf.h})
away_before=826379ca0aaeb1e6cb6bb44f5358d4ad9c69370a9702182195d4fbd293ce4351
away_after=ef959acfd5012055c57cbbb8ace93df98f154a965ca2639ca49f828f80a2fc61
away_digest() {
  (cd "$1" && shasum -a 256 "${away_files[@]}" | shasum -a 256 | cut -d' ' -f1)
}
if [[ "$(away_digest "$src")" == "$away_before" ]]; then
  stage="$(mktemp -d "$root/away.XXXXXX")"
  trap 'rm -rf "$stage"' EXIT
  mkdir -p "$stage/lib/include/chiaki" "$stage/lib/src"
  for path in "${away_files[@]}"; do cp "$src/$path" "$stage/$path"; done
  patch -s -f -d "$stage" -p1 < Scripts/away.patch
  test "$(away_digest "$stage")" = "$away_after"
  for path in "${away_files[@]:0:7}"; do mv "$stage/$path" "$src/$path"; done
  rm -rf "$stage"
  trap - EXIT
fi
# Check the complete previous manifest plus the remote implementation.
# The additional patch applies only to the isolated, pinned export.
psn_before=422cab3f13c60cfa786059b9880b2c4cbf5104100e862af36131f9369c5a7c13
psn_after=e764b4b158133556c45bd87ebc4a2e504cc5d39ea138b6b8a0803d3b4dfa6310
psn_files=("${away_files[@]}" lib/src/remote/holepunch.c)
psn_digest() {
  (cd "$1" && shasum -a 256 "${psn_files[@]}" | shasum -a 256 | cut -d' ' -f1)
}
if [[ "$(psn_digest "$src")" == "$psn_before" ]]; then
  test "$(away_digest "$src")" = "$away_after"
  stage="$(mktemp -d "$root/psn.XXXXXX")"
  trap 'rm -rf "$stage"' EXIT
  mkdir -p "$stage/lib/include/chiaki" "$stage/lib/src/remote"
  for path in "${psn_files[@]}"; do cp "$src/$path" "$stage/$path"; done
  patch -s -f -d "$stage" -p1 < Scripts/psn-lifetime.patch
  test "$(psn_digest "$stage")" = "$psn_after"
  for path in lib/include/chiaki/session.h lib/src/{session,remote/holepunch}.c; do mv "$stage/$path" "$src/$path"; done
  rm -rf "$stage"
  trap - EXIT
fi
# Check the PS5 list before a device can be bound or requested. Build 14
# exports with the earlier lifetime patch can update from their cached digest.
psn_files+=(lib/include/chiaki/remote/holepunch.h)
devices_before=b5ce03d9b8c5b77ecf2efb97a479f5c229d0bd7148db7d7f7d6888cae5e86301
devices_after=b45c3681df6b9f8fe373195d246a4e222a60cf396390b1d465d5c1bd147749f2
if [[ "$(psn_digest "$src")" == "$devices_before" ]]; then
  stage="$(mktemp -d "$root/devices.XXXXXX")"
  trap 'rm -rf "$stage"' EXIT
  mkdir -p "$stage/lib/include/chiaki/remote" "$stage/lib/src/remote"
  for path in "${psn_files[@]}"; do cp "$src/$path" "$stage/$path"; done
  patch -s -f -d "$stage" -p1 < Scripts/psn-devices.patch
  test "$(psn_digest "$stage")" = "$devices_after"
  for path in lib/include/chiaki/{session,remote/holepunch}.h lib/src/{session,remote/holepunch}.c; do
    mv "$stage/$path" "$src/$path"
  done
  rm -rf "$stage"
  trap - EXIT
fi
# LumaDeck 2026-12-14. Check the same four-file update from a known
# device-patched input on both clean builds and existing Build 14 caches.
control_after=6236697248a47795858b56d95608e8651834cacd2aae2c83c3c2454a970a6939
if [[ "$(psn_digest "$src")" == "$devices_after" ]]; then
  stage="$(mktemp -d "$root/control.XXXXXX")"
  trap 'rm -rf "$stage"' EXIT
  mkdir -p "$stage/lib/include/chiaki/remote" "$stage/lib/src/remote"
  for path in "${psn_files[@]}"; do cp "$src/$path" "$stage/$path"; done
  patch -s -f -d "$stage" -p1 < Scripts/psn-control.patch
  test "$(psn_digest "$stage")" = "$control_after"
  for path in lib/include/chiaki/remote/holepunch.h lib/src/{session,takion,remote/holepunch}.c; do
    mv "$stage/$path" "$src/$path"
  done
  rm -rf "$stage"
  trap - EXIT
fi
# LumaDeck 2026-12-14. Keep a home console on its physical interface when
# a system VPN claims the same address. Update from the control digest.
link_after=3ebcee60602c264057dffb2a77534b33791f2629a501fe2051cf17255727b20d
if [[ "$(psn_digest "$src")" == "$control_after" ]]; then
  stage="$(mktemp -d "$root/link.XXXXXX")"
  trap 'rm -rf "$stage"' EXIT
  mkdir -p "$stage/lib/include/chiaki/remote" "$stage/lib/src/remote"
  for path in "${psn_files[@]}"; do cp "$src/$path" "$stage/$path"; done
  patch -s -f -d "$stage" -p1 < Scripts/link.patch
  test "$(psn_digest "$stage")" = "$link_after"
  for path in lib/include/chiaki/{session,takion}.h lib/src/{session,ctrl,senkusha,streamconnection,takion}.c; do
    mv "$stage/$path" "$src/$path"
  done
  rm -rf "$stage"
  trap - EXIT
fi
test "$(psn_digest "$src")" = "$link_after"
Scripts/away.sh
if [[ ! -x "$root/python/bin/python3" ]]; then python3 -m venv "$root/python"; fi
py="$root/python/bin/python3"
if ! "$py" -c 'import google.protobuf; assert google.protobuf.__version__ == "5.29.6"' 2>/dev/null; then
  "$py" -m pip install --disable-pip-version-check protobuf==5.29.6
fi
cmake -S "$src" -B "$out" -G Ninja -DCMAKE_BUILD_TYPE=Release \
   -DCMAKE_POLICY_VERSION_MINIMUM=3.10 -DCMAKE_OSX_ARCHITECTURES=arm64 \
   -DCMAKE_PREFIX_PATH="/opt/homebrew/opt/openssl@3;/opt/homebrew/opt/protobuf@29" \
   -DOpus_INCLUDE_DIRS=/opt/homebrew/opt/opus/include -DOPENSSL_ROOT_DIR=/opt/homebrew/opt/openssl@3 -DPYTHON_EXECUTABLE="$py" \
   -DCHIAKI_ENABLE_GUI=OFF -DCHIAKI_ENABLE_CLI=OFF -DCHIAKI_ENABLE_TESTS=OFF \
   -DCHIAKI_ENABLE_FFMPEG_DECODER=OFF -DCHIAKI_ENABLE_PI_DECODER=OFF \
   -DCHIAKI_ENABLE_STEAMDECK_NATIVE=OFF -DCHIAKI_ENABLE_STEAM_SHORTCUT=OFF \
   -DCHIAKI_ENABLE_SPEEX=OFF -DCHIAKI_LIB_ENABLE_OPUS=ON \
   -DCHIAKI_USE_SYSTEM_JERASURE=OFF -DCHIAKI_USE_SYSTEM_NANOPB=OFF \
   -DCHIAKI_USE_SYSTEM_CURL=OFF -DCURL_USE_LIBPSL=OFF -DCURL_USE_LIBSSH2=OFF \
   -DUSE_LIBIDN2=OFF -DUSE_NGHTTP2=OFF -DCURL_ZSTD=OFF -DCURL_BROTLI=OFF
cmake --build "$out" --target chiaki-lib --parallel 4
