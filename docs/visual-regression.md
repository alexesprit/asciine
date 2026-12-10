# Offscreen visual regression

Run `make check-visual VISUAL_SCENE=aquarium` on a macOS machine with Metal and full Xcode. The target compiles `asciine-render`, captures CPU and GPU candidates, and compares each backend to its own approved reference. `VISUAL_SCENE` accepts `aquarium` (the default), `spheres`, or `ocean-drive`. The conventional reference path is `Tests/visual/reference/<scene>/`, with `manifest.json` directly inside it. Override it with `VISUAL_REFERENCE=/path/to/complete/capture`, including a pre-change candidate when checking a behavior-preserving change.

```sh
make check-visual VISUAL_SCENE=spheres
make check-visual VISUAL_SCENE=ocean-drive VISUAL_REFERENCE=/path/to/reference
```

A missing reference, incompatible fixture plan or format, camera mismatch, stage mismatch, or tool error fails the requested check. No reference is generated or approved automatically. The screensaver and macOS UI are never launched.

Each run creates a fresh `build/visual.XXXXXX` directory. Its `candidate/` contains PNGs and stage data. Its `report/` contains a Markdown summary, JSON results with per-frame metrics and image paths, and difference PNGs for every frame and stage. Comparison errors are saved in `report.json`. Open the PNGs directly from disk. Black represents equality. Composite differences show absolute RGB deltas amplified 8×, with white marking changed alpha. Grid maps show differences in grayscale, with categorical changes in white. `make clean` removes these runs.

## First run from a fresh checkout

After `make bootstrap`, run `make ci` on a supported development machine with Metal and a logged-in graphical session. It runs static checks, unit and integration tests, and same-build CPU/GPU parity without historical rendering captures. `make check-reef`, `make check-spheres`, and `make check-ocean-drive` also run independently of approved references. Parity compares backends from the current build; it does not establish visual compatibility with an earlier revision.

Visual regression is a separate, explicit workflow. Obtain an approved capture for the scene and rendering environment from the project owner, then place it at the conventional per-scene path or supply its path explicitly. Existing captures at other paths remain usable through `VISUAL_REFERENCE`; moving one into the conventional location requires the owner's approval. Never substitute a newly generated capture merely to make a failing check pass.

## Fixtures and thresholds

| Scene / preset | Seed | Output | Grid | Density |
| --- | ---: | --- | --- | --- |
| Aquarium / Blue | 2770075649 | 960×600 | 192×60 | Standard |
| Spheres / spheres | 2770075649 | 960×600 | 192×60 | Standard |
| Ocean Drive / ocean-drive | 2770075649 | 960×600 | 192×60 | Standard |

Each backend renders ticks 90, 435, and 900 at 60 simulation steps per second. Aquarium fixtures use fixed 12:00. Ocean Drive fixtures default to fixed 00:00. Use `--time-of-day HH:MM|cycle` to capture another deterministic clock configuration. In Aquarium these sample the early scene and two later swimming and tentacle states, including the first bubble burst. Scale is 1. The snapshot manifest retains the original zero minimum swim height for compatibility. Existing release references with Emerald and Twilight are accepted by matching the complete Blue fixture set. Comparisons between historical captures with all three variants still check every fixture. The scene's scripted camera runs on the same fixed timeline, and each frame records the resulting camera position, basis, focal length, aspect and optical center for exact comparison. HUD, performance lines and instrumentation are disabled.

Canonical Ocean Drive snapshots pin traffic on, ignoring `ASCIINE_OCEAN_NO_TRAFFIC`, and record the effective `trafficEnabled` Boolean in every frame input. Different declared traffic configurations fail fixture compatibility before stage comparison. Historical Ocean Drive manifests missing this field remain readable by `snapshot inspect`, but cannot be used for verification, even against another historical capture: their traffic configuration is unknown. Do not infer it from pixels or promote a replacement reference. Other scenes retain their existing compatibility policy.

| Stage | Allowed absolute delta per channel |
| --- | --- |
| Coverage, material tags and object IDs, ASCII glyph indices | Exact |
| Eye-space depth, lighting, material parameters | 0.0001 |
| Cell RGB, glow RGB, final RGB | 1 of 255 |
| Glow and final alpha | Exact |

A single sample beyond its limit fails that stage. The JSON includes sample counts, changed counts, over-limit counts, mean absolute delta and maximum absolute delta. Keep the Metal device, macOS and Swift/Metal toolchain pinned for routine checks. GPU rasterization and system font rendering can vary across environments. For a second environment, save and review a separate reference and set `VISUAL_REFERENCE` to its path.

The manifest automatically records revision, device, OS, fixture inputs, camera, and build provenance for the executable and the shader libraries used by the capture. Make writes hash-bound `.build.txt` receipts when producing these artifacts. Swift compiler versions come from compile-unit producers in the executable's UUID-matched dSYM, including distinct producers in a mixed build. Xcode version and build number describe the environment selected at the build invocation, not a claim that every reused object was compiled there. Metal library receipts retain each AIR input's compiler receipt as well as the linker version. Cached artifacts retain their original receipts; capture never substitutes the currently selected tools' versions.

Keep receipts beside binaries and shader libraries when relocating them. Missing or stale receipts, missing debug information, and unavailable version queries are explicitly unknown. Direct SwiftPM builds without Make receipts can still capture with unknown provenance. Older format-1 manifests without provenance remain readable and inspectable; comparison also requires the applicable fixture metadata described above. Comparison JSON and Markdown expose both captures' provenance (empty JSON arrays mean unavailable for older manifests); toolchain differences alone do not fail a comparison.

## Inspect an object in a saved frame

To inspect the nearest palm in an Ocean Drive capture, select its backend, tick and numeric owner ID.

```sh
build/asciine-render snapshot inspect build/ocean-snapshots --backend gpu --tick 90 --owner 30 --out build/palm-inspection
```

Open `inspection.png` to see the saved composite on the left and the selected owner's visible cells in white on the right. The command prints and saves `summary.txt` with the visible cell count, lighting range and median for shaded cells, mean and most frequent resolved RGB colors, and glyph counts. A fully occluded or absent owner has zero visible cells. Background cells are excluded even when selecting owner 0.

Inspection reads existing format-1 stage data offline. Use `--preset NAME` if a historical capture contains several presets at the same tick. The output directory must be new. Omitting `--out` creates `build/BACKEND-PRESET-TICK-owner-ID` relative to the current working directory. Use `--out build/NAME` for custom diagnostic output so cleanup removes it.

## Snapshot storage and approval

Version control contains source code, deterministic fixture definitions and seeds, capture parameters, comparison thresholds, and test logic. It also contains intentional documentation media, runtime assets and small synthetic test fixtures. Rendering baselines are not test inputs to commit.

Approved references live in Git-ignored `Tests/visual/reference/<scene>/` and survive `make clean`. Keep them read-only during development. Older references can be archived under Git-ignored `Tests/visual/history/` without implying current approval. A historical capture is evidence to inspect, not a replacement reference to use automatically. Candidate captures, stage dumps, reports, difference images and diagnostics belong under `build/` and are temporary. Explicit CLI output paths remain supported; choose a path under `build/` for temporary work.

Each snapshot has a manifest, PNGs and row-major stage files compressed as raw DEFLATE (Apple Compression zlib format). The stage file contains coverage (U8), owner (U8 material and little-endian U16 object ID), forward eye depth (Float32), lighting (Float32), material parameters (three Float32 values), glyph index (U8), cell RGB, glow RGBA, and final BGRA. Float32 values are little-endian. Empty depth and attributes are stored as zero. Lighting is stored for shaded geometry, and material attributes store the direct RGB value for unshaded geometry. Format compatibility alone does not guarantee equivalent rendering semantics; inspect differing stages, source revisions and fixture inputs before deciding why a comparison failed.

To create or replace a reference, the project owner chooses a source revision and rendering environment after the core work merges. Capture into a new temporary directory with the existing snapshot tool:

```sh
make build/asciine-render
build/asciine-render snapshot capture build/proposed-reference "$(git rev-parse HEAD)" --scene spheres
build/asciine-render snapshot compare Tests/visual/reference/spheres build/proposed-reference build/proposed-report
```

Use the scene's deterministic clock defaults, or pass `--time-of-day HH:MM|cycle` for Aquarium or Ocean Drive. For a first reference there is nothing to compare against; review every backend's images, stage data, manifest and environment provenance directly. For a replacement, also review the comparison report and explain each rendering difference. Missing or outdated references require owner review, never automatic regeneration or relaxed thresholds.

After explicit approval, archive the previous complete reference outside `build/`, then move the approved complete capture into the per-scene reference directory. Do not overwrite an existing reference in place. Repeat `make check-visual VISUAL_SCENE=spheres` against it to check reproducibility. Capture, comparison and inspection reject existing output directories. See [AGENTS.md](../AGENTS.md) for the per-change workflow.

New scenes extend the existing snapshot fixture plan and comparison tool, and reuse `check-visual` and this storage contract. Keep same-build parity, historical visual regression, and unit/integration tests separate; do not add scene-specific reference storage or another comparison implementation.
