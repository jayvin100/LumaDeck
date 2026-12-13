#!/bin/sh
set -eu
cd "$(dirname "$0")/../.."
Experiments/Hybrid/prepare.sh
xcrun swiftc -O -swift-version 5 -parse-as-library -D HYBRID_CHECK \
    -module-cache-path .build/hybrid/module-cache Experiments/Hybrid/*.swift -o .build/hybrid/check
exec .build/hybrid/check
