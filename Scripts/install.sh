#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
sourceApp="$PWD/.build/LumaDeck.app"
dest="$HOME/Applications/LumaDeck.app"

require_stopped() {
  if /usr/bin/pgrep -x LumaDeck >/dev/null; then
    echo "Quit LumaDeck before upgrading." >&2
    exit 1
  else
    test "$?" = 1
  fi
}

require_stopped
test "$(plutil -extract CFBundleIdentifier raw "$sourceApp/Contents/Info.plist")" = app.lumadeck.local
if [[ -e "$dest" ]]; then
  test "$(plutil -extract CFBundleIdentifier raw "$dest/Contents/Info.plist")" = app.lumadeck.local
fi
/usr/bin/python3 -I Scripts/sign-local.py --sign-package

# Copy and verify on the destination volume before disturbing the current app.
mkdir -p "$HOME/Applications"
backup="$(mktemp -d "$HOME/Applications/.lumadeck-backup.XXXXXX")"
stage="$backup/Candidate.app"
ditto "$sourceApp" "$stage"
codesign --verify --deep --strict "$stage"
cmp "$sourceApp/Contents/MacOS/LumaDeck" "$stage/Contents/MacOS/LumaDeck"
require_stopped
if [[ -e "$dest" ]]; then mv "$dest" "$backup/Previous.app"; fi
if ! mv "$stage" "$dest" || ! codesign --verify --deep --strict "$dest"; then
  if [[ -e "$dest" ]]; then mv "$dest" "$backup/Failed.app"; fi
  if [[ -e "$backup/Previous.app" ]]; then mv "$backup/Previous.app" "$dest"; fi
  exit 1
fi
if [[ ! -e "$backup/Previous.app" ]]; then rmdir "$backup"; fi
echo "Installed LumaDeck."
