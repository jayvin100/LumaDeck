#!/bin/bash
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
exec python3 "$root/Scripts/fixture.py" "${1:-$root/.build/fixture.hevc}"
