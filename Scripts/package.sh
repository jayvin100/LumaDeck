#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
Scripts/deps.sh
Scripts/neural.sh
swift build -c release -j 4
bin="$(swift build -c release --show-bin-path)"
app="$PWD/.build/LumaDeck.app"
contents="$app/Contents"
resources="$contents/Resources"
rm -rf "$app"
mkdir -p "$contents/MacOS" "$resources"
cp Info.plist "$contents/"
cp "$bin/LumaDeck" "$contents/MacOS/"
ditto "$bin/LumaDeck_LumaDeck.bundle" "$resources/LumaDeck_LumaDeck.bundle"
cp -R COPYING THIRD_PARTY_NOTICES.md Licenses "$resources/"
swift Scripts/icon.swift .build/LumaDeck.iconset
iconutil -c icns .build/LumaDeck.iconset -o "$resources/LumaDeck.icns"
plutil -lint "$contents/Info.plist"
test "$(lipo -archs "$contents/MacOS/LumaDeck")" = arm64
# SwiftPM also builds the numerical tests. Package only the playback model.
find "$resources/LumaDeck_LumaDeck.bundle" -name FSRCNNX-8.metal -type f -delete
test -z "$(find "$resources" -name FSRCNNX-8.metal)"
for shader in FSRCNNX-16.metal Changes.metal Video.metal; do
  test -n "$(find "$resources" -name "$shader" -size +0c)"
done
if otool -L "$contents/MacOS/LumaDeck" | tail -n +2 | grep -Ev '^[[:space:]]+(/usr/lib/|/System/Library/|@rpath/libswift)'; then
  echo "External dependency in LumaDeck" >&2
  exit 1
fi
codesign --force --sign - --timestamp=none "$app"
codesign --verify --deep --strict "$app"
echo "Verified $app"
