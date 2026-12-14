#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
Scripts/deps.sh
Scripts/neural.sh
Scripts/away.sh test
Experiments/PSN/check.sh
python3 -B Experiments/Playback/test_summary.py
python3 -B Experiments/Playback/test_payload.py
python3 -B Experiments/Presentation/spacing.py --test
swift test -j 4
Experiments/Audio/check.sh
Experiments/Audio/receiver.sh
Scripts/neural.sh verify
Experiments/Reuse/run.sh
Experiments/Apple/run.sh verify
Scripts/fixture.sh
Experiments/Pipeline/run.sh verify Direct
for q in Spatial Advanced Playback; do .build/offscreen/measure "$q" .build/fixture.hevc verify; done
.build/offscreen/measure Playback .build/fixture.hevc exact
Experiments/Presentation/run.sh build
.build/presentation/present test
Scripts/package.sh
.build/LumaDeck.app/Contents/MacOS/LumaDeck --smoke .build/fixture.hevc Playback
