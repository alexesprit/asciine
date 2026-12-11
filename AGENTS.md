# Architecture boundaries

Before editing a scene, the host, capture tools, or shared rendering, read [scene organization](docs/scene-organization.md) and the relevant contract in [scene rendering](docs/scene-rendering.md). Identify the component that owns the behavior and trace its affected callers. Use the existing owner when it can satisfy the request.

If a change would transfer ownership, give two components authority over the same state or calculation, put scene-specific policy in shared code, or alter a shared contract, run the `review` skill before making that edit. Scope the architecture review to the affected contract, its implementation, and its callers. Explain the current owner, the proposed change, and its effect on callers. Obtain explicit confirmation before changing shared behavior.

Before finishing, check the actual diff against the same boundaries. If it introduced an unplanned crossing, run the same focused review and share its findings with the user.

## Rendering reviews

In the existing `review` workflow for rendering changes, trace a representative graphics concept from the normal entry point to its consumer. Check that established graphics terms lead to the implementation, related mathematical operations can be read together, and names describe what the code computes.

At changed stage boundaries, verify execution order, producer and consumer, coordinate spaces, units, and packed representations. Trace in both directions between the Metal entry point and the Swift pipeline creation, resource bindings and mirrored layout. Check the slots present for each affected specialization, along with record strides and offsets. Check that algorithm code, orchestration, and resource lifetime stay with their existing owners.

Check that related operations, such as BSDF evaluation, sampling and PDFs, can be read together. Extract a calculation when the new boundary makes its inputs, outputs and caller easier to understand. At the declaration that owns a non-obvious contract, look for concise source documentation of inputs, guarantees, assumptions, approximations, or side effects that affect callers or readers. Verify the documentation against the implementation. Report concrete issues with navigation, algorithm locality, or documentation through the existing review findings.

# Documentation

Document the current system. Keep durable information that helps readers understand, maintain, use, or extend it, such as ownership, contracts, assumptions, limitations, and reproducible workflows. Refer to the source for readily derived implementation details. Prefer updating existing documents and remove outdated material as the system changes.

Keep research reports, benchmark results, audit findings, migration histories, and discarded alternatives in final responses, PR descriptions, research branches, or Git-ignored build artifacts. Current verification instructions should accept a suitable reference build without requiring a historical commit.

# Commit messages

Write commit subjects in the imperative mood. Start with a capitalized verb, such as `Add`, `Fix`, or `Remove`.

# Testing and verification

Use the repository [testing skill](.agents/skills/testing/SKILL.md) when implementing or refactoring rendering, adding defect tests, reviewing assertion quality, changing rendering verification tools, or diagnosing correctness-test failures. It is automatically applicable to those tasks and may also be invoked as `$testing`. It owns verification-method and fixture design; the [testing guide](docs/testing.md) owns commands and suite requirements.

Choose focused checks for the affected contract during development, then run the appropriate required integration checks and `make ci` before completion. Required suites must actually execute without skips; missing prerequisites or unsupported configurations are coverage gaps to report, not successful verification. Report executed checks, failures, unavailable coverage and useful artifact paths explicitly. Do not present unexecuted commands as passed. Documentation-only work needs documentation checks and CI, not unrelated captures or measurements.

Routine checks and their subprocesses must remain non-interactive. Obtain explicit desktop-owner authorization before foreground workflows, installed-screensaver activation, pointer capture, general-pasteboard manipulation, physical-display checks or intrusive energy measurements. Coordinate GPU-heavy checks and measurements with other active agents/worktrees; keep builds and competing CPU/GPU work outside measurement windows. Preserve useful failure artifacts under `build/`.

The testing skill complements scene-development and the rendering contracts; it does not authorize shared-behavior changes or invoke unrelated skills. `compare-builds` remains available only on explicit `$compare-builds` invocation. The explicit invocation policies for reference-driven-rendering and tooling-retrospective remain unchanged; graphics-learning remains educational guidance.

# Development commands

Use `make help` for the supported command list, the [testing guide](docs/testing.md) for suite commands and execution contracts, and the [development guide](docs/development.md) for builds and interactive development.

- `ASCIINE_FOREGROUND_AUTHORIZED=1 make test-foreground`: run only with explicit desktop-owner authorization.
- `make run-screensaver`: installs and activates the system saver; explicit desktop-owner authorization is required.

Periphery exceptions live next to the declarations they cover, including buffers read by Metal shaders. Check macOS and Metal runtime usage before removing a flagged declaration.

# Visual regression checks

For simulation or rendering changes in any supported scene, use the existing snapshot workflow below. Run both checks on the same Metal-capable Mac with the same OS and Swift/Metal toolchain.

1. Before editing, run `make check-visual VISUAL_SCENE=<scene>` against the approved local reference in `Tests/visual/reference/<scene>/`. If it passes, record the `build/visual.XXXXXX/candidate` path as your pre-change snapshot. If the reference is missing or comparison fails, report it and preserve any reports; a deterministic pre-change capture may still be used explicitly for behavior-preservation checks, but it does not become approved.
2. After editing, run `make check-visual VISUAL_SCENE=<scene> VISUAL_REFERENCE=build/visual.XXXXXX/candidate` using the actual pre-change path. Use that same snapshot for every retry and link the run's `report/report.md`. Keep the pre-change directory through verification, since `make clean` removes it.
3. For the next core change, repeat the approved-reference check and record a fresh pre-change snapshot.

Approved references remain read-only during development. Only the project owner explicitly approves and replaces them after the core work merges. Never regenerate or promote a reference to resolve a failing check, and never relax thresholds for stale captures. Intentional appearance changes require an explicit owner decision about expected visual differences and reference promotion.

Use the [visual regression guide](docs/visual-regression.md) for reference paths, storage, creation, compatibility, comparison and replacement procedures. New scenes must reuse the existing snapshot implementation and per-scene reference convention. `make ci` requires no approved captures.

# Performance investigations

Use the [offscreen engine performance workflow](docs/engine-performance.md) by default for simulation, rendering, and engine regression investigations. Comparison methodology belongs to the explicitly invoked [compare-builds skill](.agents/skills/compare-builds/SKILL.md).

Use the [testing skill](.agents/skills/testing/SKILL.md#route-measurement-questions) to select other measurement boundaries; operational contracts live in the linked specialized guides.
