---
name: testing
description: Choose Asciine verification boundaries, independent rendering expectations, and discriminating fixtures when implementing or refactoring rendering, adding defect tests, reviewing assertions, changing verification tools, or diagnosing correctness failures.
---

# Test the affected contract

Read [AGENTS.md](../../../AGENTS.md) for mandatory execution, architecture and visual-reference rules. Identify the behavior's owner, affected callers, and the claim the check must establish before choosing a test. Use the smallest boundary that observes that contract, then verify integration through the production path. Do not run every category for every change.

## Separate four properties

- **Consistency:** observations of the same computation agree: CPU/GPU parity, repeated deterministic frames, uploaded bytes versus producer arrays, or recomputed aggregates versus raw samples. Useful evidence, but both sides can share a defect.
- **Plausibility:** independent constraints hold: covered shaded depth and lighting are finite; serialized frame latencies fit the loop; GPU duration fits completion latency; calling-thread CPU time fits its applicable clock bounds. Use the actual contract and its allowances. Process CPU time can exceed wall time; overlapping GPU stages need not sum to command duration.
- **Correctness:** output matches an independently established expectation. Prefer literal values, small analytic geometry, independently calculated pixel coordinates, explicit packed bytes, or known mathematical relationships. Production-generated data must not be the sole oracle for that producer. Require positive evidence that the intended workload and execution path ran.
- **Sensitivity:** a relevant defect makes the check fail for the intended reason. For significant new or strengthened assertions, use focused negative inputs, controlled corruption or an isolated mutation when appropriate. Confirm the expected assertion fails, restore valid behavior, then rerun the same check successfully. A setup error proves nothing. Trivial tests need no mutation exercise; do not build a general mutation framework.

State which properties support the conclusion. When diagnosing a failure, distinguish fixture incompatibility, unsupported configuration, command/resource failure and output mismatch before changing assertions.

## Choose the boundary

Commands, filters, opt-in wrappers and prerequisites belong in the [testing guide](../../../docs/testing.md).

| Boundary | Use it to establish | Limit |
| --- | --- | --- |
| Headless engine tests | Geometry, projection, depth math, packing, deterministic simulation and lifecycle rules | Pure math cannot establish shader bindings or hardware execution. |
| Offline CLI/configuration tests | Argument validation, settings isolation, serialization, result validation and failure handling | Synthetic input does not prove the requested workload actually ran. |
| Metal integration | Swift/Metal ABI, real shader output, clipping, resolves, composition, readback and resource lifetime | Successful command completion alone says nothing about correct pixels. |
| Same-build CPU/GPU parity | Agreement across backend representations and full-scene integration | Shared mistakes can pass; retain independent oracles. |
| Snapshot capture/comparison | Deterministic intermediate stages and historical visual behavior | Requires compatible fixtures; does not decide artistic desirability. |
| Native AppKit integration | Run-loop/lifecycle behavior, effective settings, IOSurface model-layer handoff | Layer handoff does not establish compositor presentation or scanout. |
| Packaged host smoke | Signed bundle loading, resource packaging, callbacks and teardown | Advancing frame counters do not prove IOSurface publication. |
| Authorized foreground tests | Visible Options, focus, local input monitor and pointer capture | Intrusive; does not substitute for physical-display verification. |
| Offscreen performance | Serialized engine completion cost and throughput for a controlled workload | Neither layer-update throughput nor presented FPS. |
| Native host throughput | Scheduler and layer-update throughput | Layer submissions are not presented FPS. |
| Energy benchmark | System rail power/energy under the documented delivered workload | Rail estimates exclude display electricity and total wall power. |

Use offscreen float output to test extended-range values, not physical-display EDR. Add host or display verification only when that is the affected contract and authorization permits it.

## Build discriminating rendering fixtures

Control seeds, civil clocks, simulation steps, camera pose, viewport, scale, density and effective renderer settings. Fixed civil time alone does not freeze simulation. Use the production factory/bindings when those are under test; an isolated shader fixture and a production-path check answer different questions.

Choose only the properties relevant to the defect:

- Asymmetric dimensions, nonuniform values, distinct neighboring colors and unequal channels expose transposition, indexing and channel swaps that uniform images hide. Nonzero grid origin, clipped cells, coordinate orientation and edge samples expose incorrect space conversions.
- Specify complete identifiers and literal packed layouts, including high bytes, byte order and native BGRA channel order. Exercise the relevant pixel formats, bytes per pixel, aligned row strides and multiple rows to distinguish payload from padding.
- Derive depth/projection, lighting, glow and composition expectations independently in their actual spaces and units. Use tolerances justified by quantization or numerical precision. Avoid round-tripping through the production decoder as the only expectation.
- Assert positive occupancy and a known owner at selected interior cells before comparing depth or colors. Empty output must not pass vacuous comparisons. Require finite covered values while preserving intentionally undefined background attributes and supported sentinels.
- Assert requested versus effective configuration, real execution-path presence, and the documented fallback or rejection. A requested path-tracing flag does not establish that a tracer ran.
- Keep independent frame resources alive through GPU completion; check command status/errors before readback. Exercise failure propagation or retry when that is the contract, rather than swallowing errors or comparing stale buffers.

Representative current fixtures to consult, without copying their entire scope:

- [CameraDepthTests.swift](../../../Tests/AsciineMetalTests/Rendering/CameraDepthTests.swift): `perspectiveSurfaceDepthMatchesAnalyticalOcclusion` expects owner and literal depth 2.5; clipping tests use explicit barycentric lighting expectations.
- [VerificationTests.swift](../../../Tests/AsciineMetalTests/Rendering/VerificationTests.swift): literal full-owner bytes, finite covered samples with allowed background sentinels, and native-format multiple-row readback with padded source rows.
- [HDRStabilizationTests.swift](../../../Tests/AsciineMetalTests/Rendering/HDRStabilizationTests.swift): `compositorSelectsOffsetCellsAndLiteralAtlasPixels` and `hdrPackingHasIndependentGlowGlyphAndHUDValues` separate independent composition/packing oracles from upload consistency.
- [NativeHostTests.swift](../../../Tests/AsciineHostTests/NativeHostTests.swift): `completedFramesPublishTheRenderedIOSurfaceToTheCanvas` observes actual surface identity and A→B→A reuse in an unordered window.

## Preserve visual behavior

Follow the mandatory pre/post-change workflow in AGENTS.md and the [visual regression contract](../../../docs/visual-regression.md) for commands, formats, provenance, historical compatibility and tolerances. Control and record effective scene inputs. Establish fixture compatibility before interpreting rendering equality: incompatible inputs are not a rendering regression. Never silently infer missing historical metadata. Interpret unknown provenance and toolchain differences under the comparison contract; do not invent stricter or more permissive compatibility rules.

Structural refactoring should preserve visual behavior; interpret intentional appearance changes against the owner-approved expected differences required by AGENTS.md.

## Route measurement questions

Measure performance when changing a plausible hot path, investigating a regression, or validating a performance claim. Choose engine completion, native layer updates, or energy according to the claim, using [engine performance](../../../docs/engine-performance.md), [host throughput](../../../docs/testing.md#visual-and-throughput-verification), or [energy](../../../docs/energy-benchmark.md). For temporal diagnostics use [temporal accumulation](../../../docs/temporal-accumulation.md). These measurements are separate from correctness verification.

For build comparison and revision screening methodology, use [compare-builds](../compare-builds/SKILL.md) only when explicitly invoked. The [engine performance guide](../../../docs/engine-performance.md#run-one-structured-trial) owns the canonical structured trial and result-validation contracts; its [diagnostic timing section](../../../docs/engine-performance.md#interpret-diagnostic-stage-timings) owns metric boundaries, overlapping stages, missing samples and aggregation. Consult those contracts before interpreting results rather than substituting similarly named measurements.

## Finish with evidence

Follow [AGENTS.md](../../../AGENTS.md#testing-and-verification) for required checks, execution restrictions, coordination and completion reporting. Keep focused failure evidence sufficient to distinguish the affected contract and reproduce the observation; avoid permanent diagnostic infrastructure for a one-off investigation.

The skill owns verification methodology. Scene placement and backend ownership remain with [scene-development](../scene-development/SKILL.md); explicit artistic-reference matching remains with [reference-driven-rendering](../reference-driven-rendering/SKILL.md); [graphics-learning](../graphics-learning/SKILL.md) teaches concepts; explicitly requested [tooling-retrospective](../tooling-retrospective/SKILL.md) analyzes completed work. None of these grants permission to expand implementation or desktop scope.
