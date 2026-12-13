#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
sourceApp="$PWD/.build/LumaDeck.app"
dest="$HOME/Applications/LumaDeck.app"
codesign --verify --deep --strict "$sourceApp"
test "$(plutil -extract CFBundleIdentifier raw "$sourceApp/Contents/Info.plist")" = app.lumadeck.local
mkdir -p "$HOME/Applications"
if [[ -e "$dest" ]]; then
  test "$(plutil -extract CFBundleIdentifier raw "$dest/Contents/Info.plist")" = app.lumadeck.local
  if pgrep -x LumaDeck >/dev/null; then echo "Quit LumaDeck before upgrading." >&2; exit 1; fi
  backup="$(mktemp -d "$HOME/Applications/.lumadeck-backup.XXXXXX")"
  mv "$dest" "$backup/Previous.app"
fi
if ! ditto "$sourceApp" "$dest" || ! codesign --verify --deep --strict "$dest"; then
  if [[ -n "${backup:-}" ]]; then
    if [[ -e "$dest" ]]; then mv "$dest" "$backup/Failed.app"; fi
    mv "$backup/Previous.app" "$dest"
  fi
  exit 1
fi
echo "Installed $dest"
