# Experiment E · exact decoded frame reuse

Run `Experiments/Reuse/run.sh` from the project root. This standalone Swift 6
and Metal probe generates synthetic IOSurface-backed CVPixelBuffers. It never
opens a console connection, reads recordings, or changes playback behavior.

## Correctness

Two distinct surfaces qualify only if their output contexts match and every
active Y, Cb and Cr code matches. Each GPU thread reads a 2×2 luma block and its
chroma pair, reducing any difference to a shared flag. Integer texel coordinates
avoid filtering. FP32 reads of normalized 8-bit and 16-bit textures preserve
adjacent codes. This is conservative even for P010 storage padding bits.
Row-stride padding lies outside the image and is ignored. Both buffers and all
Core Video texture wrappers remain live through completion.

The key includes the source format, dimensions, both sets of Core Video
attachments, crop, drawable and video geometry, display identity and revision,
stream generation, format revision and renderer settings revision. The caller
must provide immutable attachments and advance revisions on any relevant
change outside the buffer, including format-description metadata, fallback
color choices, scale, EDR, shader parameters and adaptive quality. Unrelated
metadata may invalidate a possible hit. Unknown formats, odd dimensions,
mapping errors and GPU errors must force fresh rendering. An unchanged
packet size, frame number, pointer or cadence never establishes equality.

The deterministic tests use 70×38 frames for partial threadgroups. They cover
P010 and NV12 in video and full range, first and final luma, isolated Cb and Cr
changes, low storage bits, different row padding, all samples changed, and an
equal pair after a difference. Metadata tests cover PQ, matrix, primaries,
chroma siting, mastering display and content light including a value change
under an existing key. Core Video discarded the initial all-zero mastering
payload on this machine. The test now uses a valid big-endian payload and
verifies that attachments survived insertion.

## Optional timing

Only after checking for competing jobs and fixing brightness, use
`Experiments/Reuse/run.sh --time`. The wrapper compiles first and invokes the
project idle gate to serialize and screen the run. It performs the correctness
checks, then times identical, one-Cr-code-changed and fully changed 1920×1080
P010 pairs separately. Each case reuses two resident surfaces for 30 warmups
and 300 measured comparisons. GPU command duration and host round trip from
key check to completed flag read are reported separately in milliseconds
using nearest-rank percentiles. Texture creation, key construction, decode,
rescaling, compositing and presentation are excluded. Repeat in independent
idle windows and record run variance and host conditions before comparison.

## Decision pending

Synthetic equality establishes neither gameplay duplicate frequency nor
energy savings. This probe serializes a GPU readback for verification. Such a
wait can add a scheduling bubble to every unique frame. Keep the experiment
outside playback until matched decoded footage establishes a useful exact
hit rate and an end-to-end test demonstrates a gain after cache storage,
invalidation, synchronization and display costs. Compare against a completed
immutable reference frame and its paired result. A mutable scratch texture
or recycled drawable cannot serve as that result. A UI-only redraw of the
same known frame can reuse completed output without a content comparison
when the entire key still matches.

Partial reuse remains separate. Any future tiled implementation must include
the neural receptive-field halo, chroma footprint and final reconstruction
filter, then verify seams against a full recompute. This probe makes only
whole-frame decisions and performs no interpolation.
