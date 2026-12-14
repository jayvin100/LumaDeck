# Experiments A–F

These are independent questions. A faster luma kernel does not establish a better display path. Validate a candidate first with synthetic inputs, then a complete pipeline, then matched moving material.

| Area | Initial result on M4 Pro | Decision |
| --- | --- | --- |
| A · Core ML, Neural Engine, Metal 4 ML | Converted both intact models with FP16 and FP32 weights. All 16 small arithmetic checks passed. The full-size plan preferred ANE for both FP16 models with all compute units. The optional Metal package builder was absent. | Keep Core ML in the lab. Full-size CPU/ANE policy took 23.60 ms p95 for resident prediction alone. Runtime placement remains unconfirmed. Revisit only with a changed topology or execution path. |
| B · VideoToolbox low-latency SR | Device supported the API. 1920×1080 returned no factors. 1280×720 advertised 1.5× and 8-bit 420v. | Exclude from the live Main10 path on this configuration. Do not downconvert to force a trial. Reprobe on OS updates. |
| C · MetalFX Spatial | Device reported support. RGBA16Float HDR patch test produced finite RGB and stayed inside the test tolerance. | The [integrated trial](BENCHMARKS.md) includes conversion, scaling and placement. Motion output differed substantially from dense. Keep in the lab pending blinded review. Temporal reconstruction lacks reliable motion and depth inputs. |
| D · Native Metal FSRCNNX | Six dispatches per model. An all-half Advanced checkerboard missed the RMSE bound. FP32 extraction and reconstruction plus half storage and mapping passed the unchanged bound. | One playback renderer uses all 16 channels. The other variants are offline comparisons. A separate [Winograd experiment](../Experiments/Dense/README.md) changes how the four mapping convolutions are evaluated. |
| E · Exact frame reuse | 34 GPU equality cases and 19 context checks passed. New source arrivals drive live rendering. | Build 4 compares luma locally on the GPU for exact tile reuse. Whole-frame reuse remains experimental. Never infer equality from size or parity. |
| F · Adaptive control | Bounded histograms, memory pressure, thermal state, GPU timing, drops and presentation gaps inform an optional controller. Deterministic pressure and hysteresis tests passed. | Experimental only. Confirm transition cost, perceptual impact, long-session stability and thermal behavior. |

## Reproduction and limits

- [A, B and C](../Experiments/Apple/README.md) contain the probes, model converter, metadata, placement limitations and Apple references. A compute policy permits devices. A plan predicts placement. Neither proves actual execution or net energy savings.
- [D](../Experiments/Neural/README.md) includes model provenance, checksums, independent double-precision reference, full-image comparisons on five small patterns and arithmetic variants. The maximum absolute error observed with Advanced was 0.011230 on a normalized code scale. Both reference widths passed the numerical gate. Neither demonstrates indistinguishable output on text, reflections or motion.
- [E](../Experiments/Reuse/README.md) covers Y+UV changes, metadata, format, scaling, crop, display and setting invalidation. The [production tile implementation](../Experiments/Neural/README.md) keeps the seven-pixel halo and redoes final composition with the current chroma and color settings.
- [F](../Tests/LumaDeckTests/QualityController.swift) is a lab-only controller that starts on the 8-channel model. The controller observes non-overlapping windows of 120 completions, requires multiple strained windows for a performance downgrade, reacts to pressure and delays promotion. Thresholds are hypotheses. The live app never changes model width.
- [The integration lab](../Experiments/Pipeline/README.md) measures GPU work, callback timing and offscreen completion. The [display experiment](../Experiments/Presentation/README.md) compares immediate and display-link-gated submission using [actual presentation timing](https://developer.apple.com/documentation/metal/mtldrawable/presentedtime). See [performance history](BENCHMARKS.md).

## Council implementations

[Three new candidates](../Experiments/Challengers/README.md) share the same decoder, compositor and clips. The [synthetic corpus](../Experiments/Tutor/README.md) supplies training and held-out teacher examples. The [independent display-resolution reference](../Experiments/Reference/README.md) retains high-resolution originals before degradation. The [presentation lab](../Experiments/Presentation/README.md) can overlap reconstruction with drawable acquisition, request a fixed target time or set a minimum interval between presentations. It can limit drawable depth and request a higher refresh rate independently of submission. Synthetic input profiles include staggered arrivals and close pairs. All these switches are confined to offline binaries.

The [offline audio experiment](../Tests/LumaDeckTests/AudioTests.swift) simulates ten minutes at nominal clock and ±100 ppm with variable callback sizes and packet timing. Interpolation can compensate slow drift in this model. It cannot replace missing packets, and its audible quality has not been established. The live output does not resample to correct drift. A [separate receiver test](../Experiments/Audio/receiver.c) checks delivery of redundant encoded units before concealment. Build 7 uses that receiver fix and smooths abrupt transitions at the audio output.

## Quality protocol

Use the same source frames, transfer function, output size and display conditions. Match range, chroma siting and the reference-white scale before comparing crops. Blind the preset labels and randomize order. Include near-black ramps, highlight steps, HUD edges, fine fences, foliage, specular reflections, rapid pans and repeated motion. Note clipping, ringing, shimmering, ghosting and softness separately. Record rejected or ambiguous results as such. No private captures belong in Git.

## Build 11 follow-up

- [Cooperative loads](../Experiments/Cooperative/README.md) preserve all 16 channels and change the four mapping kernels. [Strip processing](../Experiments/Strips/README.md) reduces intermediate allocations and recomputes halos. Time each independently.
- [Composition](../Experiments/Composition/README.md) holds neural reconstruction fixed while testing clamped polyphase luma, cubic chroma and luma guidance. Compare all 120 originals, both pans and the static HUD.
- [Matched render costs](../Experiments/Parity/README.md#isolated-render-cost) exclude CPU texture uploads and output readbacks. The pixel scorer and cost runner both require the active HQ shader and filter passes.
- [Fullscreen and passive visits](../Experiments/Presentation/README.md#window-and-process-activity) hold source timing and rendering fixed and change window and activity policy independently. Require both repeats before selecting a presentation policy.
- The [clock experiment](../Experiments/Audio/clock.c) estimates a target queue depth from observations, then tests limited corrections against matched clocks, offsets and stalls. Keep the production audio callback separate.
