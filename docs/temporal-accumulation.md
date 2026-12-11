# Temporal accumulation

## Interactive sample diagnostics

Run `make run`, select GPU path tracing, and use **Playback → Trace Samples** for 1, 2, 4, 8 or 16 fresh spp. This is a standalone session override, not a saved screen-saver preference. The default remains four fresh spp with bounded history. At 8/16 the sidebar and HUD show `Temporal bounded → off` and the compatibility reason; samples are neither clamped nor silently changed. Returning to a supported count reconstructs the tracer with clean bounded history. Rasterization keeps its own resources and reports the sampling request as inactive.

`PathTracingSettings.temporalCompatibilityIssue` is shared by strict tracer/CLI validation and interactive resolution. Existing CLI requests such as `raytrace --mode path-tracing --samples 8 --temporal bounded` remain errors; use explicit `--temporal off` for a high-spp CLI experiment. The interactive host records requested and effective settings and reports the fallback. No temporal algorithm support is added.

## Bounded history

The [Metal path-tracing preset](scene-rendering.md#select-metal-path-tracing)
uses bounded history. The standalone `raytrace` subcommand uses fresh
sampling by default. Select `--mode path-tracing --temporal bounded` with 1, 2, or 4
fixed samples per cell (spp). Bounded history and progressive accumulation
are mutually exclusive.

## Rendering contract

Each viewport's `PathTracer` owns its history, previous camera and instance
poses, and sample stream. The renderer serializes reuse of CPU-writable
inputs and discards a failed tracer. The temporal pass reads the previous
history and writes the next history to a separate buffer before spatial
filtering, glyph resolve, and overlays. Cells without a traced surface
clear their history. Scene and renderer resets, camera cuts, and major
lighting changes invalidate reuse. Invalidation within a tracer keeps the
sample stream advancing. A new tracer starts fresh.

Reprojection maps a rigid hit and its geometric normal into the previous
instance pose. It selects a single nearby history cell that agrees on
instance identity, material, depth, and normal within the previous viewport's
screen support. Changing an instance's mesh or stable ID breaks correspondence.
Face appearance updates retain bounded history on cells whose surface still
matches. Progressive accumulation restarts when face appearance changes.

`TemporalMotion` in Swift maps a rigid hit from current world space to prior
world space. For deformation, the transform maps prior mesh-local vertices
into prior world space. The shader projects the reconstructed surface with
the prior camera and selects a history sample in `nearestHistory`. See the
[host motion and bindings](../Sources/Asciine/Rendering/PathTracing/PathTracer.swift)
and [temporal kernel](../Sources/Asciine/Rendering/PathTracing/Shaders/PathTraceTemporal.h).

For deformation, the scene adapter supplies the mesh pose and keeps topology
and vertex indexing fixed for the life of the trace scene. The tracer
reconstructs the previous hit from its primitive, barycentrics, the previous
rendered vertices, and the previous instance transform. Reuse requires
primitive agreement and the same visible side of the surface. A large change
in interpolated shading normals rejects reuse. Acceleration owns the
previous rendered vertex snapshot. The tracer reads it before recording the
current pose on the same command buffer as the history update. A refit by
itself leaves that snapshot intact.

With bounded temporal accumulation and adaptive glyphs, Reef also uses the
prior triangle projection to set the glyph hysteresis margin. Radiance can reuse
a neighboring prior cell, while a glyph stays at its original cell and requires
the same prior instance, face tag, material, and primitive there. Other scenes
use the instance translation and camera to estimate glyph motion.
See the [glyph resolve kernel](../Sources/Asciine/Rendering/PathTracing/Shaders/PathTraceResolve.h).

History memory scales with the viewport's cell count and instance capacity.
Deformation adds per-cell correspondence data and a snapshot that scales
with the deforming mesh's vertex count. Diagnostic export adds per-cell
planes.

## Blend and limitations

Direct lighting and visible emission stay fresh. History blends the
stochastic transport in linear light. A large local RGB lighting change
rejects reuse. A moderate change or a different directional shadow blocker
limits the prior contribution.

With `n` fresh paths and current weight `a`, total sample mass is bounded at
32. If `q` is the sum of squared normalized path weights, the update is
`q' = (1-a)^2 q + a^2/n`. The reported nominal effective path count, `1/q`,
describes weight concentration. Reprojection can correlate neighboring cells
and reuse transport sampled under earlier conditions. Reflections and indirect
lighting can lag when they change without a corresponding change in the
primary surface or its direct lighting.

## Capture and compare

Swift and Metal render, measure GPU time, export diagnostics, and run matched
comparisons, scoring, and visualization through the versioned capture manifest
and its binary planes.

```sh
make build/asciine-render
build/asciine-render temporal capture build/temporal-run --fixtures camera --seeds 7
build/asciine-render temporal benchmark build/temporal-run --fixtures camera --seeds 7 \
  --validator Tools/performance/benchmark.py
build/asciine-render temporal score build/temporal-run
build/asciine-render temporal montage \
  build/temporal-run/captures/camera/7/bounded-2/grid-0012 build/temporal-montage
```

Use a fresh output directory for each run, including after an interruption.
Score either stage on its own or combine them in one run directory. The
driver records exact commands, fingerprints the executable, shaders, and
assets, and verifies completed artifacts before scoring. In a combined run
both stages must use the same build, host, and device. The benchmark fixtures
and seed must be present in the capture. Cut, lighting-step, and wetting
fixtures are capture-only. Use `--help` for fixture choices and run lengths.
The default measured interval spans two camera-motion cycles after 30 warmup frames.
Timing uses independent structured trials with opt-in profiling in separate processes.
Stage means include valid observations only and report coverage. Historical legacy
logs remain readable, but their timing contract differs; see the
[performance guide](engine-performance.md#specialized-diagnostics).

For individual captures, `raytrace --help` lists the diagnostic and sequence
options. Use `--fresh-only` with bounded history to apply only fresh radiance
while maintaining history with the same sample stream. Reference captures
use `--reference-spp` with `--trace-seed` and `--denoise off`. For Ocean
Drive, `--no-wind` holds the palms at rest while the rest of the scene advances.
Use the structured performance runner or `raytrace --benchmark-trial` for measurements of a single configuration
or `Tools/raytrace/benchmark.sh` for the fixed raster and path tracing suite.
Keep capture and measurement outputs under `build/`.

The temporal runner reads each renderer's `raytrace --help` to select the
path-tracing mode it accepts. This lets a current tool compare with older
binaries. Scoring reads the original recorded arguments and artifact hashes.
When adding a stage to a historical run with its original renderer build,
the runner repeats the historical spelling from the completed stage.

### Read the scores

Independent 512-spp references restart on each output frame and use
separate trace seeds. Luminance RMSE and signed error compare covered cells
against their mean pre-spatial linear luminance. Changed-tag RMSE is a
screen-space disocclusion proxy. On same-tag cells, residual step RMS
measures how much the candidate's frame-to-frame change differs from the
reference change. Positive signed lag means the candidate trails a
substantial reference luminance change. Excess glyph flips count candidate
changes where the first reference's glyph stays stable, on same-tag cells.

Use `--region LEFT TOP RIGHT BOTTOM` for an optional grid rectangle with
exclusive right and bottom edges. Repeat `--region-tag` to include specific
packed tags in decimal or hexadecimal. Region RMSE applies both filters
when both are supplied. History outcome fractions use traced cells.

Throughput counts offscreen completions. Total GPU time comes from
unprofiled command buffers. Temporal compute time uses separate profiled
trials and excludes the subsequent deformation snapshot copy. Means use only
available observations and report their coverage; no observations yields `nan`.

New benchmark execution requires Python 3.11 or later and an explicit
`--validator` path to the repository's `Tools/performance/benchmark.py`.
The native driver invokes it once after the matrix. Its canonical result validator
checks exact requested arguments and complete plans, effective configuration,
raw timing invariants and workload/device compatibility. Only profiling, sample
count and temporal mode may differ within a fixture matrix. The validation
request and summaries are bound to completed provenance by artifact hashes.
Scoring reads these validated summaries without executing Python or reimplementing
timing validation. A failed validation leaves the benchmark stage incomplete.

Historical legacy text logs remain readable. Structured temporal runs without
canonical summaries must be rerun with `--validator`; the earlier partial Swift
checks are not evidence of canonical validation. Raw structured trial schemas
and measurement semantics remain unchanged.

## Diagnostic format 1

`capture.json` marks a complete traced frame and records the grid and
output dimensions, frame index, camera, scene and trace seeds, render
arguments, device, composite path, and plane names. Planes are tightly
packed in little-endian row-major grid order, with x moving fastest.
Multiply the first three channels of `raw-attributes.f32` by the fourth
to recover pre-spatial linear RGB for scoring.

| Plane | Format and meaning |
| --- | --- |
| `fresh-radiance.f32` | Four floats per cell. Linear RGB before history and a 0/1 traced mask. |
| `temporal-radiance.f32` | Four floats per cell. Applied pre-spatial linear RGB and a 0/1 traced mask. |
| `temporal-stats.f32` | Four floats per cell. Age in frames, nominal effective paths, estimated variance in linear-luminance², and applied prior weight. |
| `temporal-events.u32` | One unsigned word per cell. The low byte is the event reason. The next byte is the outcome (0 accepted, 1 retained with a lighting limit, 2 fully rejected). |

Bare word 11 marks an untraced cell. Reason 11 with outcome 2 means a traced
cell found no eligible prior surface. Outcome 1 can occur when the computed
fresh weight already meets the lighting limit. In fresh-only mode the
applied prior weight is zero. Age, effective paths, variance, and events
still describe the maintained history. Variance estimates the luminance
variance of stochastic transport. The montage uses a shared radiance exposure
and labels the numeric scales and clipping limits. [Event codes and colors](../Tools/diagnostics/TemporalCapture.swift)

## Verification

Run `make check-temporal-tools` for Metal-free capture and metric tests,
`make check-raytrace` for native rendering and diagnostic fixtures, and
`make check-raytrace-host` for the packaged saver lifecycle. The traced Options
preview runs in the [owner-authorized foreground smoke test](testing.md#foreground-smoke-and-manual-verification).
Run the host check on a supported Mac with an awake display.

For bitwise temporal-off parity, build a reference `asciine-render` in a
separate checkout and keep its shaders and assets beside it. Use a reference
that defaults to fresh sampling for `raytrace`, exports compatible
diagnostic planes, and has matching Ocean Drive assets and fixture geometry. The comparison
checks both unfiltered and adaptive resolve on the same machine.

```sh
build/asciine-render temporal parity build/temporal-parity \
  --baseline /path/to/reference/build/asciine-render
```
