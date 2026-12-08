---
name: compare-builds
description: Compare Asciine saver builds across selected commits to find throughput regressions. Use only when explicitly invoked with $compare-builds; screens a commit range quickly, then confirms suspicious drops with the full FPS comparison.
---

# Compare Asciine builds

Run this workflow only when the user explicitly invokes `$compare-builds`. Its purpose is to locate meaningful CPU or GPU throughput regressions across a requested set of commits without running the full comparison for every candidate.

## Choose the comparisons

- Resolve the requested commit range and list its commits in chronological first-parent order. If the user supplied a specific list, preserve that order and compare neighboring builds.
- Use one instrumented `.saver` build per selected commit. Build them before measuring, so compilation does not interrupt the measurement series. Preserve them and their reports under the ignored `build/` directory.
- If the range, endpoint, or ordering cannot be inferred, ask one concise question before building.

## Build and screen

Build each revision with the repository's energy-instrumented saver mode, using an isolated detached worktree so the user's checkout and index stay untouched. Use the current repository instructions for the supported build command. Remove only temporary worktrees created by this run after their bundles have been preserved. Do not run `make clean`.

Compare neighboring binaries with the existing prebuilt-bundle path:

```sh
make check-fps \
  FPS_REFERENCE=/path/to/before.saver \
  FPS_CANDIDATE=/path/to/after.saver \
  FPS_WARMUP=5 FPS_DURATION=8 FPS_REPETITIONS=1
```

This is a screening pass: one measurement per build and backend, with short warm-up and measurement windows. Compare each transition in chronological order. Treat a drop of 8% or more as suspicious and flag it for confirmation. The 8% threshold is a triage heuristic, not a confidence interval; one-trial results have no useful estimate of run-to-run variation. Do not present small changes as reliable.

Keep all runs on the same Metal-capable Mac, display configuration, OS, Swift toolchain, and quiet logged-in desktop. Ensure automatic screensaver activation is disabled. If conditions change or a run reports mismatched display grids/settings, discard that comparison and rerun it under matched conditions.

## Confirm suspicious transitions

For any drop at or beyond the screening threshold, rerun that pair using the default full comparison:

```sh
make check-fps FPS_REFERENCE=/path/to/before.saver FPS_CANDIDATE=/path/to/after.saver
```

The default is four trials per build and backend, 5 s warm-up and 12 s measurement, ordered in before–after–after–before blocks. Use the full report's means, sample standard deviations, and percentage changes to judge whether the drop exceeds normal variation. If needed to pinpoint the boundary, confirm the suspect build against both its predecessor and successor.

## Report

Give a compact chronological table with the commit transition, quick CPU/GPU deltas, whether it crossed the screening threshold, and a link to the comparison report. For confirmed drops, include full means, standard deviations, and deltas, and link the confirmation report. State the machine conditions and identify any noisy or invalid run. Keep artifacts in `build/`; do not commit reports or binaries.

Do not edit application code, amend commits, push, or alter the user's branches as part of this comparison. Do not remove existing build artifacts; clean up only temporary worktrees created by this run.
