# Offscreen engine performance

Use `Tools/performance/benchmark.py` on a Metal-capable Mac with full Xcode and Python 3.11 or later. It builds and preserves standalone `asciine-render` artifacts, runs trials serially, and writes individual JSON results and a comparison or scan report under `build/performance/`. The renderer uses the same simulation, renderer, shaders, and compositor as the existing offscreen tools. This guide owns command, artifact, workload and measurement contracts. Comparison and revision-screening methodology lives in [compare-builds](../.agents/skills/compare-builds/SKILL.md), invoked only explicitly as `$compare-builds`.

## Compare preserved builds

```sh
before=$(Tools/performance/benchmark.py preserve --revision BASE)
after=$(Tools/performance/benchmark.py preserve)
Tools/performance/benchmark.py compare "$before" "$after" --workload aquarium-cpu
Tools/performance/benchmark.py compare "$before" "$after" --workload aquarium-cpu --profile standard
Tools/performance/benchmark.py compare "$after" "$after" --workload ocean-raster --aa --profile standard
```

`preserve` builds the current worktree, including non-ignored local changes. `--revision` instead builds a clean Git archive. Both use isolated build directories. A cache hit verifies the executable, libraries and assets and skips compilation. Build receipts record the source revision and worktree status, digest of the staged source, exact build command, Xcode, Swift and Metal versions and SDK, protocol versions and SHA-256 hashes of the standalone executable, shader libraries and runtime meshes. Each executable loads the shaders and assets beside it. Build and run artifacts are Git-ignored.

For A/B, artifact contents may differ as part of the tested change. A/A with `--aa` requires identical executable, shader and asset bytes under both labels. Comparisons require matching measured intervals, settings and effective workload, OS and Metal device, and measurement semantics. The structured result schema and measurement semantics are versioned independently. Optional fields may be added to a compatible schema, and missing optional fields remain unavailable. Schema 2 requires effective scene configuration. Rebuild schema 1 artifacts for comparison because their workload fingerprints omit scene controls. The timing contract remains measurement version 1. Changes to timing boundaries, synchronization, or workload execution require a new measurement version. Treat a different build toolchain as part of the experimental change and record that choice.

## Choose the workload and trial length

The defaults use seed 7, initial simulation time 7.25 s, classic glyphs, SDR and a 1080×680 target with 0.5 cell scale and a 360×114 grid.

| Workload | Simulation and camera | Quick frames | Standard frames |
| --- | --- | ---: | ---: |
| `aquarium-cpu` | Frozen at noon, authored view | 30 | 120 |
| `ocean-raster` | Fixed midnight, rain on, required bundled assets, advances at 60 simulated steps/s | 120 | 360 |
| `spheres-trace` | Frozen, frame-indexed rotation, four samples, two bounces, adaptive resolve, bounded history | 120 | 360 |

Quick runs one ABBA block. A standard comparison adds a BAAB block. Each letter starts an independent process. The report gives independent trial means, sample SD, block deltas, and reference block means. Positive time deltas mean higher cost. The tool leaves ambiguous results open; use the comparison skill for interpretation and control selection.

All profiles default to 250 ms of device prewarm on a disposable scene and 30 warmup frames on a fresh measurement scene. The first measured frame is index 30 regardless of measurement length. Within a comparison, preserve the full interval. Extending the interval of an advancing scene or moving camera also changes the sampled workload. Use `--profile thorough --blocks N --frames N` for explicitly requested more repetitions or longer windows. `--warmup` and `--prewarm-ms` can be overridden when investigating setup effects.

For custom offscreen settings, give the existing renderer flags after `--` and set the measured frame budget explicitly.

```sh
Tools/performance/benchmark.py compare "$before" "$after" --profile standard --frames 120 -- \
  --mode raster --scene aquarium --time-of-day 12:00 --freeze --camera-motion translation \
  --size 1080x680 --cell-scale 0.5 --seed 7 --time 7.25
```

Routine profiles use an unprofiled loop; `--stages` opts into profiling and changes encoder and sampling work. Stage samples follow the [diagnostic timing contract](#interpret-diagnostic-stage-timings).

## Scan a revision range

```sh
Tools/performance/benchmark.py scan BASE..TIP --workload ocean-raster
Tools/performance/benchmark.py scan --artifacts "$before" "$after" --workload ocean-raster --confirm 1 2
```

`BASE..TIP` includes both endpoints on the first-parent chain. An explicit list keeps its given order. The runner prepares every artifact before its first trial. It measures each revision once and repeats the first as a control at the beginning, after every three revisions by default, and at the end. Use `--control-every` to adjust that cadence. The report exposes neighboring completion-cost deltas and bracketing controls for the screening workflow in the comparison skill.

`--confirm BEFORE AFTER` adds a standard comparison to a scan using one-based screening indices. The reported artifact paths also support a separate `compare` invocation. Reports record build, initial screening, confirmation and overall duration separately. The control range describes observed drift and supplies no universal threshold.

Routine historical support starts with this tooling. For an older investigation, apply equivalent measurement-only changes in an isolated worktree and run `preserve --repo PATH` from the current harness. Save the exact patch beside the report and verify that it leaves the historical rendering, simulation, shaders and assets intact. Use `scan --artifacts` or `compare` with the preserved paths. If the CLI or measurements cannot be made equivalent within that scope, the artifacts are incompatible.

## Run one structured trial

```sh
make build/asciine-render
build/asciine-render raytrace --benchmark-trial --mode cpu --scene aquarium \
  --time-of-day 12:00 --freeze --size 1080x680 --cell-scale 0.5 \
  --benchmark-prewarm-ms 250 --benchmark-warmup 30 --benchmark-frames 120
```

The renderer emits one JSON object after a successful trial and exits with an error for failed commands, invalid timestamps or unexpected fallback. Aquarium and Ocean Drive require a fixed or cycle clock. Ocean Drive requires its bundled assets. Trials use built-in rasterization or path-tracing scenes and an offscreen SDR target. A nonzero `--camera-z-offset` requires path tracing. Scheduled lighting and rain transitions and custom sequence steps are available through sequence capture. `--benchmark-profile` explicitly opts in to detailed timings. The renderer's `raytrace --benchmark-protocol` reports version identifiers without initializing Metal.

| Result field | Meaning |
| --- | --- |
| `schemaVersion`, `measurementVersion` | Serialization version and measurement semantics, respectively. |
| `workload`, `arguments`, `plan` | Effective renderer selection and fixture, original options, and zero-based warmup and measured intervals encoded as starts and counts. Scene configuration includes Ocean Drive weather, lunar and transport controls and Aquarium diagnostic and transport overrides where applicable. |
| `timings.loopMSPerFrame` | Continuous elapsed wall milliseconds from before the measured loop to after its final successful command and pool release, divided by the completion count. Includes per-frame collection. |
| `timings.completionsPerSecond` | Successful serialized offscreen completions divided by continuous loop duration in seconds, with one command buffer in flight. |
| `timings.processCPUMSPerFrame`, `timings.threadCPUMSPerFrame` | Process and calling-thread CPU clocks around the loop. The process clock includes other threads charged to the process. GPU execution and blocked wall time are outside both clocks. |
| `timings.preparationMSPerFrame` | Mean wall time from before simulation or camera preparation through encoding and command-buffer commit. Includes software rasterization and upload on the CPU backend. |
| `timings.gpuMSPerFrame` | Mean Metal command-buffer GPU end minus start time, sampled after completion. Covers encoded GPU work including final ASCII composition and any encoded acceleration updates. Queue delay before execution and CPU preparation are outside this interval. |
| `samples`, `timings.*LatencyMS` | Ordered per-frame wall latency through the synchronous Metal wait, preparation and GPU duration. Frame latency excludes subsequent collection and pool release. Median, nearest-rank p95 and maximum describe the frame sample. Independent processes provide trial repetitions. |
| `completedFrames`, `durationsMS`, `allocations`, `environment` | Successful frame count, setup/prewarm/warmup/measurement timing, Metal allocated bytes and optional peak growth for camera trials, and device, OS and thermal observations. |
| `stageSamplesMS` | Null or absent when unprofiled. Profiled trials provide one object per measured frame with finite nonnegative milliseconds for available stages. Omit unavailable stages, including all keys for a frame with no samples. |

The runner recomputes loop and completion rates from elapsed duration, and GPU time, preparation time and latency summaries from raw frame samples. It validates these aggregates after the trial process exits. GPU duration fits inside its frame latency within 1 µs of clock conversion allowance. GPU execution can begin before the end of preparation. Frame latencies are disjoint and must fit inside the measured loop, allowing floating-point roundoff.

Calling-thread CPU time fits inside process CPU time and inside the measured wall interval plus `durationsMS.cpuClockBracketing`, with an additional 10 µs per trial for accounting precision. The bracket measures wall time between the enclosing CPU clock reads and the existing loop boundaries. Historical schema 2 results without the bracket use a 1 ms trial-level allowance. Concurrent process threads can accumulate more CPU time than elapsed wall time. Stage intervals can overlap and are interpreted individually.

`--benchmark-observe` is a diagnostic for verifying a trial's last rendered scene time and native Metal clock values. Use ordinary trials for performance comparisons.

`--benchmark-trial` is the sole offscreen measurement loop. The obsolete `--benchmark` and `--benchmark-layer` commands have been removed. The [native host](testing.md#visual-and-throughput-verification) reports layer updates. Actual presentation requires display instrumentation. The [energy workflow](energy-benchmark.md) measures system rail power and energy separately.

## Coordinate measurements

The comparison runner takes a per-user advisory lock shared by cooperating worktrees on the Mac. Contention exits with a clear error. The kernel releases the lock when the owning processes exit. Keep builds and GPU work from other agents outside the measurement window. The lock covers cooperating benchmark trials and cannot prevent unrelated workloads, user activity or direct renderer invocations.

Keep power source and energy mode fixed and record competing work when relevant. Before and after measurements the runner records power source and load averages and the renderer includes its thermal state. Retain raw trials even when affected by interference. Rerun blocks with an observed disturbance, incompatible configuration, or missing timings. Nominal thermal state alone cannot establish stable CPU and GPU frequency. These trial budgets and fixtures are starting points for engineering comparisons.

## Interpret diagnostic stage timings

Whole-command GPU duration is the command buffer's GPU end minus start time.
Logical stage intervals are separate observations, not exclusive portions of that
duration. On the audited Apple M5 Pro, stage-boundary compute counters span
encoder start to end and render counters span vertex start to fragment end.
A logical stage can span several encoders. Intervals overlap under natural GPU
scheduling, and some work has no individually named stage. Their sum can exceed
whole-command duration; it cannot yield total work, exclusive percentages, or an
idle/remainder duration. Sampling behavior on other hardware is not established
by that experiment. Dispatch/draw-boundary hardware uses the existing timestamp
correlation and sampling barriers instead.

Counter results omit unsupported, unrecorded and rejected observations without
distinguishing their causes. A missing key does not establish why it is missing.
The implementation accepts positive start timestamps with end at least start
and end other than the invalid all-ones sentinel. Equal valid endpoints therefore
represent a measured zero duration. Resolution or clock-correlation failure can
make all stages unavailable. No additional sample-freshness guarantee is made.

Aggregate each stage using its own valid observation count. The host HUD reports
that count over callbacks in its reporting window; unavailable stages show zero
coverage rather than zero milliseconds. Temporal timing is relevant only for
effective path tracing with bounded history. Structured trials retain per-frame
omission of unavailable stages.

Nearest-rank p95 selects one-based rank `ceil(0.95 * N)` from sorted samples:
1 through 20 yields 19. Empty diagnostic sample sets are unavailable.

The on-screen **Show performance stats** breakdown uses calling-thread CPU time.
For CPU rasterization, geometry generation excludes primitive submission;
software rasterization includes grid clearing, and buffer preparation includes
cell/glow packing and upload. Metal stage timestamps cover mesh generation and
deformation, lighting, rasterization, resolve, post-processing and composition
where available. In CPU rasterization only final composition runs on the GPU.

Aquarium GPU raster CPU scene preparation measures calling-thread CPU time for
geometry preparation and the existing uniform, surface-lighting and stroke
preparation blocks. There is no independently timed CPU camera update: camera
reads and projections occur within preparation. The former adjacent-clock
interval did not measure camera work and has been removed. The raster HUD shows
CPU scene preparation; other CPU backend stage meanings remain unchanged.

Profiling remains opt-in diagnostic instrumentation. CPU preparation, serialized
frame completion latency, host layer updates and physical presentation FPS have
distinct boundaries and must not be substituted for whole-command GPU duration.

### Specialized diagnostics

Use `raytrace --measure-glyph-switch --glyph-style <style>` to measure three
classic-to-selected-style transitions. `selection_wall_ms` covers the style
selection call; `first_frame_completion_ms` covers drawing and waiting for its
first frame. These are wall intervals, separate from steady-state throughput.

Use `raytrace --mode path-tracing --measure-refit` on an advancing scene for
isolated acceleration updates. After 90 warmup attempts, it reports means over
valid updates from 300 attempts: `encoding_wall_ms` covers the update encoding
call and `gpu_ms` covers the isolated command buffer. `n` counts encoding-wall observations; `gpu_n` reports valid positive, ordered
GPU timestamp coverage independently. No updates reports unavailable. These commands do not run a throughput
trial or change the structured benchmark protocol.

`Tools/raytrace/benchmark.sh` runs its configuration matrix through unprofiled
structured trials and saves JSON. Temporal comparisons also use structured
trials, with three unprofiled processes followed by three separately profiled
processes per configuration. Their new reports identify `structured-v1`:
completion rate uses continuous loop duration, allocation bytes are total
end-of-trial Metal allocations, and temporal means use valid observations across
the profiled frames with explicit coverage. No observed temporal intervals means
unavailable, including when temporal reuse is disabled. Historical temporal logs
remain readable and are marked `legacy-frame-wall`; their allocation bytes are
relative to the old baseline and their rate uses summed frame wall durations.
Do not compare these timing contracts as equivalent trials. Structured artifact
schema 2 and measurement version 1 remain unchanged.

Temporal acquisition passes an explicit `--validator Tools/performance/benchmark.py`
path and requires Python 3.11 or later. One post-matrix invocation reuses this
runner's `parse_result` and `require_compatible` contracts before provenance is
completed. Expectations come from orchestration, not from the result being
validated. It checks all timing invariants, exact arguments, complete plans,
effective selections and per-fixture workload/device compatibility, excluding
only the intended profiling, spp and temporal-mode differences. Offline temporal
scoring verifies immutable artifacts and decodes canonical summaries; it does
not validate raw trials again or require the script. See the
[temporal workflow](temporal-accumulation.md#capture-and-compare) for invocation
and historical temporal-run handling.
