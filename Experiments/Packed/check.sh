#!/bin/sh
set -eu
cd "$(dirname "$0")/../.."
swiftc -O -swift-version 5 -parse-as-library -D PACKED_CHECK Experiments/Packed/*.swift -o .build/packed/check
exec .build/packed/check
