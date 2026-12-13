#!/bin/sh
set -eu
cd "$(dirname "$0")"
work=$(mktemp -d "${TMPDIR:-/tmp}/lumadeck-reuse.XXXXXXXX")
trap 'rm -f "$work/reuse"; rmdir "$work"' EXIT
xcrun swiftc -swift-version 6 -O Reuse.swift -o "$work/reuse"
if [ "${1:-}" = --time ]; then
    ../../Scripts/idle-gate.swift -- "$work/reuse" "$@"
else
    "$work/reuse" "$@"
fi
