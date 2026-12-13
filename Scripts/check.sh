#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
Scripts/deps.sh
Scripts/neural.sh
swift test -j 4
Scripts/neural.sh verify
Experiments/Reuse/run.sh
Experiments/Apple/run.sh verify
Scripts/fixture.sh
Experiments/Pipeline/run.sh verify Direct
for q in Spatial Advanced; do .build/offscreen/measure "$q" .build/fixture.hevc verify; done
Experiments/Presentation/run.sh build
Scripts/package.sh
for q in Direct Spatial Advanced; do
  .build/LumaDeck.app/Contents/MacOS/LumaDeck --smoke .build/fixture.hevc "$q"
done
