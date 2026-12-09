# Isolate the cause of a visual difference

## Check the capture and the presentation

Use the capture paths in the [rendering guide](../../../../docs/scene-rendering.md#select-and-capture-a-scene) and the stage and inspection tools in the [visual regression guide](../../../../docs/visual-regression.md). Keep inspection crops and enlarged stage images alongside full-size comparisons. If an offscreen frame looks right but the displayed frame differs, compare backing scale, cell grid, glyph rendering, and compositing through the host path. If a mismatch appears only in motion, compare at fixed ticks and inspect a sequence for flicker, lag, or loss of detail.

## Design a discriminating experiment

State the competing explanations, the stage where each predicts a difference, and the observation that would rule it out. Keep the capture conditions fixed and change one input or mechanism. Use inputs with distinct expected outputs to establish whether a control reaches the draw or resolve path before trying to tune it. Prefer a small fixture that still goes through the production adapter and compositor when those stages matter. Return to the scene to verify that the result survives its normal content and state.

- If a surface barely separates from its background, inspect coverage or ownership, the resolved glyph and color, and the composite in order. A difference present in resolved colors that disappears in the composite directs the investigation toward presentation. If ownership already differs, investigate the upstream geometry or visibility path.
- If changing a material control has no visible effect, exercise it at two distinct values with fixed geometry and lighting. Inspect the material input at the relevant stage and the output it is expected to affect. A stale input and an effect lost to output quantization call for different remedies.
- If a detail appears in a high-quality still and vanishes at the target settings, hold scene state fixed while testing one relevant constraint such as sampling or cell density. Then check animation and the intended performance budget. Record the settings at which the detail survives.

## Compare independent behavior when needed

Use a small independent implementation or offline renderer when the expected result is hard to derive or the production path hides where the discrepancy begins. Match inputs and assumptions such as geometry, projection, lighting, sample placement, and output mapping wherever they affect the feature. Compare the earliest stage the two paths share. If the independent implementation reproduces the effect under equivalent constraints, investigate implementation or integration. If it does so only with extra samples, different lighting, or higher resolution, isolate the dependency before drawing conclusions about capability.

Record the hypothesis, controlled change, observed output, and resulting classification with the captures. Preserve cases that can be repeated with the production path. When the evidence fits multiple explanations, leave the cause unresolved and identify the next discriminating observation.
