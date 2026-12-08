# Offscreen visual regression

Run `make check-visual` on a macOS machine with Metal and the Apple Swift toolchain. The target compiles `asciine-render`, captures CPU and GPU candidates, and compares each backend to its own saved reference under `Tests/visual/reference`. It exits nonzero on a mismatch or tool error. The screensaver and macOS UI are never launched.

Each run creates a fresh `build/visual.XXXXXX` directory. Its `candidate/` contains PNGs and stage data. Its `report/` contains a Markdown summary, JSON results with per-frame metrics and image paths, and difference PNGs for every frame and stage. Open the PNGs directly from disk. Black represents equality. Composite differences show absolute RGB deltas amplified 8×, with white marking changed alpha. Grid maps show differences in grayscale, with categorical changes in white.

## First run from a fresh checkout

Run `make check-spheres` on a Metal-capable Mac. It checks CPU/GPU parity and compares six frames against the sphere fixtures included in the repository.

For Aquarium, obtain the approved release capture from the project owner for the Mac and toolchain you are testing. Place the complete capture directory at `Tests/visual/reference/`, with `manifest.json` directly inside it. Then run `make check-visual`, or `make ci` for the full suite. If the capture lives elsewhere, use `make check-visual VISUAL_REFERENCE=/path/to/capture`.

**Creating the first Aquarium reference.** If the project has no approved capture yet, the owner can generate one from a clean checkout of the chosen release revision on the reference Mac.

```sh
make build/asciine-render
build/asciine-render snapshot capture build/first-aquarium-reference "$(git rev-parse HEAD)" --scene aquarium --time-of-day 12:00
```

Review the six CPU and GPU images and the fixture settings in the manifest. Once approved, move the complete capture to the previously absent path `Tests/visual/reference/` and run `make check-visual` to verify that a second capture reproduces it. For an existing reference, follow the update procedure below.

Existing Aquarium releases captured with the retired Classic lighting mode
remain readable for inspection. Comparisons with timed captures identify
that fixture input change. To prepare a replacement for owner review, use
a separate candidate directory with fixed `12:00` and the existing seed,
viewport, and ticks. Keep using an approved reference for release checks.

## Fixtures and thresholds

| Aquarium | Seed | Output | Grid | Density |
| --- | ---: | --- | --- | --- |
| Blue | 2770075649 | 960×600 | 192×60 | Standard |

Each backend renders ticks 90, 435, and 900 at 60 simulation steps per second. Aquarium fixtures use fixed 12:00. Ocean Drive fixtures default to fixed 00:00. Use `--time-of-day HH:MM|cycle` to capture another deterministic clock configuration. These sample the early scene and two later swimming and tentacle states, including the first bubble burst. Scale is 1. The snapshot manifest retains the original zero minimum swim height for compatibility. Existing release references with Emerald and Twilight are accepted by matching the complete Blue fixture set. Comparisons between historical captures with all three variants still check every fixture. The scene's scripted camera runs on the same fixed timeline, and each frame records the resulting camera position, basis, focal length, aspect and optical center for exact comparison. HUD, performance lines and instrumentation are disabled.

| Stage | Allowed absolute delta per channel |
| --- | --- |
| Coverage, material tags and object IDs, ASCII glyph indices | Exact |
| Eye-space depth, lighting, material parameters | 0.0001 |
| Cell RGB, glow RGB, final RGB | 1 of 255 |
| Glow and final alpha | Exact |

A single sample beyond its limit fails that stage. The JSON includes sample counts, changed counts, over-limit counts, mean absolute delta and maximum absolute delta. The reference was captured on Apple M5 Pro with macOS 26.6.2 and Apple Swift 6.4. Keep the Metal device, macOS and toolchain pinned for routine checks. GPU rasterization and system font rendering can vary across environments. For a second environment, save and review a separate reference and set `VISUAL_REFERENCE` to its path.

## Inspect an object in a saved frame

To inspect the nearest palm in an Ocean Drive capture, select its backend, tick and numeric owner ID.

```sh
build/asciine-render snapshot inspect build/ocean-snapshots --backend gpu --tick 90 --owner 30 --out build/palm-inspection
```

Open `inspection.png` to see the saved composite on the left and the selected owner's visible cells in white on the right. The command prints and saves `summary.txt` with the visible cell count, lighting range and median for shaded cells, mean and most frequent resolved RGB colors, and glyph counts. A fully occluded or absent owner has zero visible cells. Background cells are excluded even when selecting owner 0.

Inspection reads existing format-1 stage data offline. Use `--preset NAME` if a historical capture contains several presets at the same tick. The output directory must be new. Omitting `--out` creates `BACKEND-PRESET-TICK-owner-ID` in the current working directory.

## Snapshot storage

The local release baseline lives in the Git-ignored `Tests/visual/reference/` directory and survives `make clean`. Its manifest records source revision, host, fixture inputs and camera parameters. Each frame has a visible PNG and a row-major stage file compressed as raw DEFLATE (Apple Compression zlib format). The stage file contains coverage (U8), owner (U8 material and little-endian U16 object ID), eye depth (Float32), lighting (Float32), material parameters (three Float32 values), glyph index (U8), cell RGB, glow RGBA, and final BGRA. Float32 values are little-endian. Empty depth and attributes are stored as zero. Lighting is stored for shaded geometry, and material attributes store the direct RGB value for unshaded geometry.

After the core work is merged, the project owner can capture a proposed baseline from the selected revision into a fresh path and review the diff against the current release baseline. After approval, archive the previous release baseline and move the approved capture into `Tests/visual/reference/`. Capture and comparison both reject existing output directories. See [AGENTS.md](../AGENTS.md) for the per-change workflow.

```sh
make build/asciine-render
build/asciine-render snapshot capture build/proposed-reference "$(git rev-parse HEAD)" --scene aquarium --time-of-day 12:00
build/asciine-render snapshot compare Tests/visual/reference build/proposed-reference build/proposed-report
```

`asciine-render --compare` remains available for same-build CPU/GPU parity and profiler validation.
