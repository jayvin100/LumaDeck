# Tidal Array · independent HDR reference

From the repository root, run `Experiments/Reference/run.sh` on a Metal-capable Mac with the project's Swift toolchain, Python 3, FFmpeg with 10-bit libx265, and ffprobe. It generates synthetic pixels entirely offline. No console, capture, model or external assets are involved. Keep generation separate from timing trials.

The two-second scene pans over a wind farm at dusk, then cuts to a dark reverse pan at frame 60. Frame numbers start at zero. Within each 60-frame shot the background moves 0.375 display pixels per frame through frame 19, accelerates through frame 35 and continues at 20.375 pixels per frame. Turbines and wire mesh move at 1.24 and 1.91 times that rate. Rotor motion, ripples, clouds, glints, thin harbor windows and near-black sky test different spatial and temporal frequencies. The reticle, heading ticks and two sizes of bitmap text stay fixed. The upper-left HUD panel occupies columns 56–503 and rows 58–171.

## Files and checks

- `.build/reference.hevc` contains 120 Annex B pictures at 1920×1080 and 60 Hz. The encoder uses Main 10, limited-range BT.2020 non-constant-luminance Y′CbCr, PQ, left-sited 4:2:0, repeated headers, AUDs, a closed 60-frame GOP and no B pictures or lookahead. The x265 target is 40 Mbps average. Short clips can differ from the target. The script reports the actual elementary-stream bitrate and SHA-256.
- By default `.build/reference/000.rgb`, `006.rgb`, …, `114.rgb` are the 20 corresponding uncompressed display images, 30,862,944 bytes each. Each is 3024×1701, top row first, with interleaved R, G, B in that order, one little-endian unsigned 16-bit word per component. Full-range 10-bit PQ codes occupy the low bits (0–1023). No header, row padding or letterbox bars. Compare to the active viewport only, starting at row 131 on the 3024×1964 offscreen target.
- `LUMADECK_FULL_REFERENCE=1 Experiments/Reference/run.sh` writes all 120 images (3.70 GB). The manifest specifies the sampling interval. Earlier manifests without that field imply six. Only the files selected by the manifest participate in scoring. Allow temporary space for a second set during regeneration.
- `.build/reference/pair.json` is atomically replaced last. The comparison hashes the actual input access units and ordered RGB bytes during the run. Only accept the final aggregate after both digests match. If the files are incomplete or the manifest is missing, regenerate the entire pair.
- The generator runs [the fixture verifier](../../Scripts/fixture.py), checks each reference size and range and compares three HUD patches against scalar ST 2084 within one code. It reports the SHA-256 of all RGB files concatenated in frame order. Allow about 620 MB for the references plus space for the clip and temporary replacements. Preserve a matched pair for every candidate. Compiler, GPU or codec differences can affect hashes across installations.

## Image formation and limits

The shader evaluates the scene on the 3024×1701 display grid in linear BT.2020, with distance-based edge coverage for fine geometry and a 1000 cd/m² component ceiling. Both outputs start from these same floating-point pixels. The RGB reference applies ST 2084 directly and rounds to 10-bit codes. For the video input the shader integrates each source pixel box in linear light using exact integer overlap weights at the 63:40 ratio on both axes. It then applies PQ, computes Y′CbCr and filters chroma horizontally with weights 1:2:1 at even luma columns and vertically with equal weights across each pair of rows. Left-edge sampling replicates the first column. Quantization follows chroma filtering. The HDR10 mastering and content-light tags duplicate the fixture's constants.

Errors against the high-resolution images include downsampling, chroma loss, quantization, encoding and reconstruction. The reference is independent of any neural teacher. This single procedural scene uses box filtering and stylized geometry. It cannot establish quality on gameplay, emulate console rate control, or establish a perceptual ranking. The default sampling interval misses short-lived artifacts. Use the [paired rendering check](../Parity/README.md) at full cadence and inspect motion, ringing, shimmer and the cut in a separate blinded trial.

## Reproduce the away bitrate comparison

Use a new isolated export. Each pass replaces the previous reference pair. Run the untimed scorer immediately after each encode. Compare aggregates only after confirming the RGB digest is the same at all three rates. See [results](../../Docs/BENCHMARKS.md#hdr-at-away-request-rates).

```sh
set -eu
Experiments/Pipeline/run.sh build Playback
for rate in 12M 20M 40M; do
    LUMADECK_FULL_REFERENCE=1 LUMADECK_REFERENCE_RATE="$rate" Experiments/Reference/run.sh
    .build/offscreen/measure Playback .build/reference.hevc truth > ".build/reference-$rate-scores.txt"
    grep '^truth aggregate' ".build/reference-$rate-scores.txt"
done
```
