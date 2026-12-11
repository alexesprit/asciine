---
name: compare-builds
description: Screen Asciine engine performance across selected commits and confirm suspicious transitions with counterbalanced offscreen trials. Use only when explicitly invoked with $compare-builds.
---

# Compare Asciine builds

Read [offscreen engine performance](../../../docs/engine-performance.md) for commands, artifacts, metric definitions, and compatible workloads.

Resolve the requested endpoints to a first-parent range, or preserve the order of an explicit revision list. Use the offscreen engine runner by default. Choose a workload that exercises the suspected cost.

## Screen and confirm

- Preserve one compatible artifact per revision. Reuse verified cache entries and finish compilation before measuring.
- Run one chronological screen with periodic controls. Compare neighboring changes and sustained shifts relative to the control range. If drift can explain a shift, repeat the affected interval in a quiet window or reverse its order.
- Treat quick comparisons as preliminary. Use local A/A controls to assess resolvable noise, then confirm selected transitions with the standard counterbalanced profile. Consider the relevant CPU or GPU metric, control drift, and agreement between blocks. Report effects that overlap noise or change direction as inconclusive.
- Coordinate with other worktrees to keep builds and GPU work outside trial windows. Run stage profiling separately when investigating a confirmed engine cost.
- Routine history starts with the offscreen trial CLI. For exceptional older revisions, preserve the exact measurement-only patch and verify the historical engine, simulation, shaders, and assets. Stop comparing a revision if equivalent workload or measurement semantics cannot be established.

## Use host throughput for a host question

For saver layer-update throughput, host scheduling, or layer submission, use `make fps-snapshot` and `make check-fps` as described in the [host throughput reference](../../../docs/testing.md#visual-and-throughput-verification). Obtain desktop authorization before using physical displays or the installed saver. Use the [energy protocol](../../../docs/energy-benchmark.md) for power or energy.

## Report results

Link reports and artifact provenance. Include the workload and revisions, build time, screen time, confirmation time, and overall time. Identify control drift, trial variability, interference, and each confirmed or inconclusive transition.
