# Experiments A–F

These are independent questions. A faster luma kernel does not establish a better display path. Validate a candidate first with synthetic inputs, then a complete pipeline, then matched moving material.

| Area | Initial result on M4 Pro | Decision |
| --- | --- | --- |
| A · Core ML, Neural Engine, Metal 4 ML | Converted both intact models with FP16 and FP32 weights. All 16 small arithmetic checks passed. The full-size plan preferred ANE for both FP16 models with all compute units. The optional Metal package builder was absent. | Keep Core ML in the lab. Confirm runtime execution with an Instruments trace and measure conversion and synchronization before adoption. |
| B · VideoToolbox low-latency SR | Device supported the API. 1920×1080 returned no factors. 1280×720 advertised 1.5× and 8-bit 420v. | Exclude from the live Main10 path on this configuration. Do not downconvert to force a trial. Reprobe on OS updates. |
| C · MetalFX Spatial | Device reported support. RGBA16Float HDR patch test produced finite RGB and stayed inside the test tolerance. | The [scaler-only trial](BENCHMARKS.md) warrants testing conversion and composition together with motion quality. Temporal reconstruction lacks reliable motion and depth inputs. |
| D · Native Metal FSRCNNX | Six dispatches per model. An all-half Advanced checkerboard missed the RMSE bound. FP32 extraction and reconstruction plus half storage and mapping passed the unchanged bound. | Selectable fixed modes. Keep Spatial as default until measured, matched evidence favors a change. |
| E · Exact frame reuse | 34 GPU equality cases and 19 context checks passed. New source arrivals drive live rendering. | Keep the GPU comparison outside the live path. Measure hits on actual decoded content and compare total overhead. Never infer equality from size or parity. |
| F · Adaptive control | Bounded histograms, memory pressure, thermal state, GPU timing, drops and presentation gaps inform an optional controller. Deterministic pressure and hysteresis tests passed. | Experimental only. Confirm transition cost, perceptual impact, long-session stability and thermal behavior. |

## Reproduction and limits

- [A, B and C](Experiments/Apple/README.md) contain the probes, model converter, metadata, placement limitations and Apple references. A compute policy permits devices. A plan predicts placement. Neither proves actual execution or net energy savings.
- [D](Experiments/Neural/README.md) includes model provenance, checksums, independent double-precision reference, full-image comparisons on five small patterns and arithmetic variants. The maximum absolute error observed with Advanced was 0.011230 on a normalized code scale. Both app variants passed the numerical gate. Neither demonstrates indistinguishable output on text, reflections or motion.
- [E](Experiments/Reuse/README.md) covers Y+UV changes, metadata, format, scaling, crop, display and setting invalidation. A tile would need the entire seven-pixel source halo. Selective execution is deferred until real savings can justify the boundary and synchronization costs.
- [F](Sources/LumaDeck/Metrics/QualityController.swift) starts Adaptive on Spatial. The controller observes non-overlapping windows of 120 completions, requires multiple strained windows for a performance downgrade, reacts to pressure and delays promotion. Thresholds are hypotheses. Fixed settings disable adaptation.
- [The integration lab](Experiments/Pipeline/README.md) measures GPU work, callback timing and offscreen completion. The [display experiment](Experiments/Presentation/README.md) compares immediate and display-link-gated submission using [actual presentation timing](https://developer.apple.com/documentation/metal/mtldrawable/presentedtime). See [performance history](BENCHMARKS.md).

## Quality protocol

Use the same source frames, transfer function, output size and display conditions. Match range, chroma siting and the reference-white scale before comparing crops. Blind the preset labels and randomize order. Include near-black ramps, highlight steps, HUD edges, fine fences, foliage, specular reflections, rapid pans and repeated motion. Note clipping, ringing, shimmering, ghosting and softness separately. Record rejected or ambiguous results as such. No private captures belong in Git.
