# Architecture boundaries

Before editing a scene, the host, capture tools, or shared rendering, read [scene organization](docs/scene-organization.md) and the relevant contract in [scene rendering](docs/scene-rendering.md). Identify the component that owns the behavior and trace its affected callers. Use the existing owner when it can satisfy the request.

If a change would transfer ownership, give two components authority over the same state or calculation, put scene-specific policy in shared code, or alter a shared contract, run the `review` skill before making that edit. Scope the architecture review to the affected contract, its implementation, and its callers. Explain the current owner, the proposed change, and its effect on callers. Obtain explicit confirmation before changing shared behavior.

Before finishing, check the actual diff against the same boundaries. If it introduced an unplanned crossing, run the same focused review and share its findings with the user.

## Rendering reviews

In the existing `review` workflow for rendering changes, trace a representative graphics concept from the normal entry point to its consumer. Check that established graphics terms lead to the implementation, related mathematical operations can be read together, and names describe what the code computes.

At changed stage boundaries, verify execution order, producer and consumer, coordinate spaces, units, and packed representations. Trace Swift pipeline creation and resource bindings to the corresponding Metal entry point and mirrored layout. Check that algorithm code, orchestration, and resource lifetime stay with their existing owners.

Check that files and symbols make related operations easy to find and keep cohesive algorithms readable in execution order. At the declaration that owns a non-obvious contract, look for concise source documentation of inputs, guarantees, assumptions, approximations, or side effects that affect callers or readers. Verify the documentation against the implementation. Report concrete issues with navigation, algorithm locality, or documentation through the existing review findings.

# Documentation

Document the current system. Keep durable information that helps readers understand, maintain, use, or extend it, such as ownership, contracts, assumptions, limitations, and reproducible workflows. Refer to the source for readily derived implementation details. Prefer updating existing documents and remove outdated material as the system changes.

Keep research reports, benchmark results, audit findings, migration histories, and discarded alternatives in final responses, PR descriptions, research branches, or Git-ignored build artifacts. Current verification instructions should accept a suitable reference build without requiring a historical commit.

# Commit messages

Write commit subjects in the imperative mood. Start with a capitalized verb, such as `Add`, `Fix`, or `Remove`.

# Development commands

| Command | What it does |
| --- | --- |
| `make help` | Lists supported development, verification, benchmark, and distribution commands. |
| `make doctor` | Checks required and optional development prerequisites. |
| `make bootstrap` | Installs Homebrew dev dependencies (`Brewfile`), Python dev environment (`uv`), and Git hooks. |
| `make run` | Opens the local working-tree saver in the interactive standalone development app with isolated development settings. |
| `make run-screensaver` | Installs, selects, and starts the production system screensaver. |
| `make ci` | Runs non-interactive static analysis, test suites, and same-build parity checks. |
| `make lint` | Runs SwiftLint on Swift sources/tools/tests, Ruff on Blender Python scripts, and rumdl on repository Markdown. |
| `make lint:fix` | Applies supported SwiftLint, Ruff, and rumdl fixes and checks for remaining violations. |
| `make format` | Checks `swift-format`, Ruff, and rumdl formatting without modifying files. |
| `make format:fix` | Formats Swift, Python, and Markdown files in place. |
| `make typecheck` | Runs Pyright static type checking on Blender Python scripts via `uv` without requiring Blender. |
| `make unused` | Runs Periphery across engine, SwiftPM tools, and host targets and fails on unused-code findings. |
| `make test` | Runs optimized headless Swift tests. |
| `make test-metal` | Runs offscreen Metal GPU integration tests. |
| `make test-host` | Runs non-interactive AppKit and packaged saver tests in a graphical login session. |
| `make test-all` | Runs all non-interactive suites (`test`, `test-metal`, and `test-host`). |
| `make test-foreground` | Runs foreground AppKit smoke tests. Explicit desktop-owner authorization is required. |
| `make check` | Runs the screensaver smoke tests. |
| `make check-weather` | Runs the headless Ocean Drive weather and rain trajectory checks. |
| `make check-traffic` | Runs the headless Ocean Drive traffic checks. |
| `make check-benchmark` | Runs the offline benchmark checks. |
| `make fps-snapshot` | Preserves an instrumented saver build for an FPS comparison. |
| `make check-fps FPS_REFERENCE=path/to/Asciine.saver` | Compares Unlimited CPU and GPU throughput against the preserved build. |
| `make check-visual` | Compares `VISUAL_SCENE` against `Tests/visual/reference/<scene>/` or an explicit `VISUAL_REFERENCE`. |
| `make dmg` | Builds the distributable `build/Asciine.dmg`. |

Periphery exceptions live next to the declarations they cover, including buffers read by Metal shaders. Check macOS and Metal runtime usage before removing a flagged declaration.

Run `ASCIINE_FOREGROUND_AUTHORIZED=1 make test-foreground` only when the desktop owner explicitly authorizes foreground execution. Get explicit authorization before verifying with the physical displays or the installed system screensaver. Keep routine test and CI targets non-interactive, including their subprocesses.

# Visual regression checks

For simulation or rendering changes in any supported scene, use the existing snapshot workflow below. Run both checks on the same Metal-capable Mac with the same OS and Swift/Metal toolchain.

1. Before editing, run `make check-visual VISUAL_SCENE=<scene>` against the approved local reference in `Tests/visual/reference/<scene>/`. If it passes, record the `build/visual.XXXXXX/candidate` path as your pre-change snapshot. If the reference is missing or comparison fails, report it and preserve any reports; a deterministic pre-change capture may still be used explicitly for behavior-preservation checks, but it does not become approved.
2. After editing, run `make check-visual VISUAL_SCENE=<scene> VISUAL_REFERENCE=build/visual.XXXXXX/candidate` using the actual pre-change path. Use that same snapshot for every retry and link the run's `report/report.md`. Keep the pre-change directory through verification, since `make clean` removes it.
3. For the next core change, repeat the approved-reference check and record a fresh pre-change snapshot.

Approved references for all scenes are Git-ignored, read-only during development, and survive `make clean`. Only the project owner explicitly approves and replaces them after the core work merges. Never regenerate or promote a reference to resolve a failing check, and never relax thresholds for stale captures. Keep candidate captures, intermediate stage dumps, reports and diagnostics under `build/`. Commit deterministic fixture inputs and test logic, not rendering baselines. Intentional runtime assets, documentation media and synthetic test fixtures retain their own version-control roles.

Same-build CPU/GPU parity and unit/integration tests are independent of historical references; `make ci` requires no approved captures. New scenes reuse the existing snapshot capture/comparison implementation and per-scene reference convention. See [the visual regression guide](docs/visual-regression.md) for reference creation, review, storage, replacement, fixture settings and tolerances.

# FPS comparisons

Use this opt-in check when investigating the throughput impact of a simulation, renderer, or frame-scheduling change. Run it on the same Metal-capable Mac with a logged-in graphical session, stable display settings, and a quiet desktop.

1. Before editing, run `make fps-snapshot`. Save the printed path to the instrumented `.saver` bundle. Keep it through all retries.
2. After editing, run `make check-fps FPS_REFERENCE=build/fps.XXXXXX/Asciine.saver`, substituting the saved path. The command builds the current working tree and runs both bundles in a local saver host with isolated preferences.
3. Link the printed `report.md` and report the mean layer updates per second, sample standard deviation, and percentage change for each backend. For a suspected regression, repeat against the same reference and check whether the slowdown exceeds normal run-to-run variation.

Each CPU and GPU comparison uses Unlimited FPS, Denser density, seed 7, and a single matched view. Two before–after–after–before blocks give four passes per build and backend. Each pass warms up for 5 seconds and measures for 12 seconds. The comparison takes about five minutes plus build time and reports deltas for interpretation. Power sampling is available separately through the [energy benchmark](docs/energy-benchmark.md). `make clean` removes the local snapshots and reports.
