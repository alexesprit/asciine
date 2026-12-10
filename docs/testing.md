# Testing Asciine

The verified toolchain is full Xcode 27.2 (27B52) with Apple Swift 6.4.2 on Apple Silicon macOS 26.6.2. Select it for the current shell if `xcode-select` points to Command Line Tools:

```sh
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
swift test
```

The local Command Line Tools Swift 6.4 build passed a focused camera run but failed the full package build when it could not load `TestingMacros`. Use full Xcode for the complete suite.

The SwiftPM package targets macOS 14 and uses Swift 5 language mode. The native saver still uses Swift 5 language mode and targets macOS 13 on arm64 and x86_64. Use the default SwiftPM driver and security settings. The build process needs writable access to its SwiftPM and compiler caches. Required integration runs need a process that can access a real Metal device, and host runs also need a logged-in WindowServer session.

| Command | Coverage and requirements |
| --- | --- |
| `swift test` | Debug headless tests. No shader libraries, device, window, or saver bundle required. |
| `make test` | Optimized headless tests. |
| `swift test list` | Test identifiers for the current checkout and toolchain. |
| `swift test --filter AsciineEngineTests` | Engine tests without CLI or benchmark targets executing. |
| `make test-metal` | Required offscreen GPU integration. Builds the seven native libraries and runs the selected Swift Testing suite. |
| `make test-host` | Required WindowServer integration, including native lifecycle and packaged saver subprocesses. |
| `make test-all` | Optimized headless, Metal, and host tests in that order. |
| `make lint` / `make format` / `make typecheck` | SwiftLint + Ruff + rumdl checks, `swift-format` + Ruff + rumdl formatting, and Pyright static typechecking for Blender Python (no Blender installation required). |
| `make ci` | Static analysis (Swift, Python and Markdown), `test-all`, parity for all three scenes, and the capture and inspection CLI checks. No historical references required. |

Markdown uses pinned `rumdl` through the same `uv` development environment as Ruff and Pyright. `make lint` and `make format` are read-only; `make lint:fix` applies supported fixes then re-lints, and `make format:fix` formats in place. `rumdl` scans repository Markdown, including `AGENTS.md`, hidden skills and untracked nonignored files, while respecting Git ignores for build output, local captures and benchmarks. Configuration lives in `pyproject.toml`: GFM tables and YAML frontmatter are supported, relative files and heading links are checked locally, and prose has no line-length limit or paragraph reflow. Code blocks are not run or delegated to external formatters. Bare GitHub video attachment URLs and independent top-level agent instruction sections retain their existing conventions. Lefthook invokes these Make targets directly; CI uses the same checks.

Use `swift test --filter 'OceanDrive.*Tests|TrafficTests|WeatherTests|PalmPoseTests|RainResolveTests'` for Ocean Drive, `swift test --filter 'SpheresWorldTests|SpheresGeometryTests|SpanningTests'` for Spheres, or `swift test --filter ReefWorldTests` for Reef. The Make aliases `check-traffic`, `check-weather`, `check-benchmark`, `check-selection`, and `check-temporal-tools` use the release configuration.

## Test ownership

`AsciineEngine` recursively discovers Swift files under `Sources/Asciine`. SwiftPM builds `AsciineEngine`, shared CLI/diagnostic/host-UI libraries (`AsciineCLI`, `AsciineDiagnostics`, `AsciineRenderToolSupport`, `AsciineHostUI`), and the Swift developer executables (`asciine-render`, `asciine-config`, `asciine-lifecycle-check`, `dmg-background`, and `asciine-benchmark`). Make owns shader compilation, `.saver` linking and packaging, and `build/asciine-host` (kept separate from `AsciineEngine` so dynamic `.saver` loading does not register duplicate `@objc(AsciineView)` classes). `make -j8` parallelizes native shader, saver, and tool builds; `make ci` builds native artifacts in parallel and runs verification stages sequentially to avoid shared test-scratch or WindowServer collisions.

Engine tests use `@testable import AsciineEngine` and put files under the corresponding scene and component directories, such as `Spheres/World`, `OceanDrive/Geometry`, or `Host/SettingsTests.swift`. Keep shared projection, layout, raster, and packing tests under `Rendering`. `AsciineBenchmarkTests` covers offline benchmark logic and its shared command/settings code. `AsciineCLITests` covers subprocess CLI contracts for saver selection, settings environment isolation, snapshot inspection, Ocean Drive capture/asset validation, raytrace capture, and temporal diagnostics (`make test` prebuilds `build/asciine-config` and passes `ASCIINE_CONFIG_BIN` to avoid recursive Make inside tests). `make test-host` verifies `DevelopmentWindowController` and `AsciineView` under real AppKit alongside packaged `.saver` host isolation checks. Normal non-Blender development and CI never execute project Python scripts; Blender asset compatibility fixtures live under `Tests/cli/` and run via `make check-ocean-blender` or `make check-ocean-assets`.

For a new scene, start with a small literal geometry or time fixture and a stable seed. Name the suite after its scene or production type and the test after the expected behavior. Use a fixed simulation tick, explicit viewport, backing scale, density, and clock sample where applicable. Use tolerances derived from the expected units, or exact comparisons for identity, replay and packed bytes. Add production factory, layout, and lifecycle coverage wherever the scene has distinct policies. Prefer read-only production values and observable outputs for fixtures. Keep test patterns scene-local until another test needs the same support.

## Metal and host coverage

`make shaders` builds the native libraries in `build/Shaders/`. The Metal suite stages that directory beside its Xcode SwiftPM test executable for the duration of the run. It uses the normal bundle-relative production loader. The Make build includes both the current and legacy variants. The suite verifies both variants load and create pipelines and uses the variant selected by the running OS for rendering.

The Metal and AppKit suites are disabled during an ordinary `swift test`. The wrappers discover suite identifiers, explicitly enable the required suite and check that every selected test starts and the test command succeeds. A missing library, device, graphical session, or suite is a failure in required mode. Choose `METAL_TEST_SHADERS=/absolute/path` with `make test-metal` when using a separately prepared directory of canonical libraries.

Use Metal tests for fields that cross the shader ABI, hardware clipping and depth, resolves and compositing, and offscreen resource lifetime. Give each fixture independent frame resources, wait for command completion and check errors before readback. The suite serializes actual draws because Spheres shares its immutable GPU mesh cache. Use native host tests for AppKit and run-loop behavior. Keep bundle loading, actual saver callbacks, preferences, and shared-world registries in isolated subprocesses. The packaged check renders both backends in preview, full-size, and virtual multi-display modes.

## Visual and throughput verification

Use `make check-reef`, `make check-spheres`, and `make check-ocean-drive` for full parity reports, spanning where supported, and the Ocean Drive capture CLI. Use `make check-snapshot-inspect` for the snapshot inspection CLI. Keep those reports and captures outside ordinary unit tests.

Use `make check-visual VISUAL_SCENE=<scene>` for separate reference-dependent regression checks. Approved references for every scene live under Git-ignored `Tests/visual/reference/<scene>/` and survive `make clean`; `VISUAL_REFERENCE=/path/to/capture` selects an explicit reference. Only the project owner approves or replaces them. Follow the creation, review, comparison and storage workflow in the [visual regression guide](visual-regression.md).

When evaluating throughput changes, build the `before` version as an instrumented `.saver` bundle and keep its path through retries. `make fps-snapshot` preserves the current checkout; to preserve a different commit, run `make saver SAVER_BUILD_MODE=energy` in that checkout. Then run `make check-fps FPS_REFERENCE=/path/to/before.saver` to build and compare the current checkout as `after`, or add `FPS_CANDIDATE=/path/to/after.saver` to compare two already-built bundles. By default each build and backend gets four trials of 5 s warm-up and 12 s measurement at fixed 12:00. For a faster screening pass, set `FPS_WARMUP=5 FPS_DURATION=8 FPS_REPETITIONS=1`; repeat suspicious changes with the defaults for confirmation. Keep settings and machine conditions identical across comparisons, and run both on the same machine with stable displays and a quiet desktop. Keep frame timing and energy measurements separate from correctness. Test native activation, hotplug, and physical monitor arrangements manually when relevant.

## Native fly-camera input checks

The packaged lifecycle check opens real AppKit windows, activates the development
host and captures the pointer. Run it serially in a logged-in graphical session;
concurrent pointer clicks, focus changes or modifier shortcuts can legitimately
release capture. Synthetic keys are posted through the normal AppKit event queue.
The responder probe identifies the test's own events by their integer Core Graphics timestamps:
W/Escape must be consumed while unrelated Space/P/R keys must be forwarded. This
keeps permitted desktop input from being misreported as a camera-key leak.

## Deterministic camera throughput

The offscreen benchmark supports frozen authored views and standalone camera poses for all three scenes and CPU, Metal raster, and path tracing. Use the same tool extension when measuring historical engines. Keep historical engine and shader sources unchanged and record the extension and artifact hashes with the results.

New path-tracing logs in the fixed raster and path-tracing benchmark suite use the `-path-tracing.txt` mode suffix. Older results may use `-rt4.txt`.

```sh
build/asciine-render raytrace --scene aquarium --mode cpu --size 1080x680 --denser \
  --seed 7 --time 7.25 --time-of-day 12:00 --freeze --benchmark --benchmark-frames 360
build/asciine-render raytrace --scene aquarium --mode raster --size 1080x680 --denser \
  --seed 7 --time 7.25 --time-of-day 12:00 --freeze --benchmark --benchmark-frames 360 \
  --camera-motion translation
```

`--camera-motion stationary|translation|rotation` applies frame-indexed poses from the initial camera while simulation stays frozen. It excludes the separate trace camera offset and motion-stress options. Use identical frame counts across comparisons. Path tracing accepts `--samples 4 --bounces 2 --temporal bounded`. Spheres has no time-of-day argument; use a fixed time for Aquarium and Ocean Drive.

The tool reports unprofiled completion throughput separately from profiled CPU/GPU stages. These offscreen completions are not display presents. Camera trials additionally report frame-time p95/max and peak growth of Metal allocated bytes during measurement; that counter does not measure CPU allocations. Preserve raw trials, counterbalance artifact order, and repeat suspicious results. Use the saver FPS workflow separately for layer updates, with a quiet desktop and stable display settings. Neither workflow measures energy.

## Native build boundary

The package dependency lets benchmark tests share the engine's frame limit, backend, scene choice and instrumentation binding types. Make links the SwiftPM engine archives into the universal saver and compiles the host and instrumented benchmark tools. The native tools depend on their current artifact layout, and the benchmark acquisition path validates the tool's build provenance. Periphery indexes those configurations directly. Any change to saver linking needs its own compatibility experiment for architecture slices, deployment target, loadable bundle, principal class, signing, resources, and telemetry.
