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
| `make test-metal` | Required offscreen GPU integration. Builds the native shader libraries and runs the selected Swift Testing suite. |
| `make test-host` | Non-interactive AppKit and packaged saver integration. Requires a graphical login session and a Metal device with path-tracing support. |
| `make test-all` | All non-interactive suites in order: optimized headless, offscreen Metal, then AppKit and packaged host. |
| `make lint` / `make format` / `make typecheck` | SwiftLint + Ruff + rumdl checks, `swift-format` + Ruff + rumdl formatting, and Pyright static typechecking for Blender Python (no Blender installation required). |
| `make ci` | Non-interactive static analysis (Swift, Python, and Markdown), `test-all`, same-build scene parity, and capture and inspection CLI checks. |
| `make test-foreground` | Native Options, window visibility and fly-camera smoke tests. Requires a graphical login session, supported Metal device, and explicit desktop-owner authorization. |

Markdown uses pinned `rumdl` through the same `uv` development environment as Ruff and Pyright. `make lint` and `make format` are read-only; `make lint:fix` applies supported fixes then re-lints, and `make format:fix` formats in place. `rumdl` scans repository Markdown, including `AGENTS.md`, hidden skills and untracked nonignored files, while respecting Git ignores for build output, local captures and benchmarks. Configuration lives in `pyproject.toml`: GFM tables and YAML frontmatter are supported, relative files and heading links are checked locally, and prose has no line-length limit or paragraph reflow. Code blocks are not run or delegated to external formatters. Bare GitHub video attachment URLs and independent top-level agent instruction sections retain their existing conventions. Lefthook invokes these Make targets directly; CI uses the same checks.

Use `swift test --filter 'OceanDrive.*Tests|TrafficTests|WeatherTests|PalmPoseTests|RainResolveTests'` for Ocean Drive, `swift test --filter 'SpheresWorldTests|SpheresGeometryTests|SpanningTests'` for Spheres, or `swift test --filter ReefWorldTests` for Reef. The Make aliases `check-traffic`, `check-weather`, `check-benchmark`, `check-selection`, and `check-temporal-tools` use the release configuration.

## Test ownership

`AsciineEngine` recursively discovers Swift files under `Sources/Asciine`. SwiftPM builds `AsciineEngine`, shared CLI/diagnostic/host-UI libraries (`AsciineCLI`, `AsciineDiagnostics`, `AsciineRenderToolSupport`, `AsciineHostUI`), and the Swift developer executables (`asciine-render`, `asciine-config`, `asciine-lifecycle-check`, `dmg-background`, and `asciine-benchmark`). Make owns shader compilation, `.saver` linking and packaging, and `build/asciine-host` (kept separate from `AsciineEngine` so dynamic `.saver` loading does not register duplicate `@objc(AsciineView)` classes). `make -j8` parallelizes native shader, saver, and tool builds. `make ci` runs verification stages sequentially within each worktree to avoid collisions in SwiftPM scratch and shader staging.

Engine tests use `@testable import AsciineEngine` and put files under the corresponding scene and component directories, such as `Spheres/World`, `OceanDrive/Geometry`, or `Host/SettingsTests.swift`. Keep shared projection, layout, raster, and packing tests under `Rendering`. `AsciineBenchmarkTests` covers offline benchmark logic and its shared command/settings code. `AsciineCLITests` covers subprocess CLI contracts for saver selection, settings environment isolation, snapshot inspection, Ocean Drive capture/asset validation, raytrace capture, and temporal diagnostics (`make test` prebuilds `build/asciine-config` and passes `ASCIINE_CONFIG_BIN` to avoid recursive Make inside tests). `make test-host` verifies `DevelopmentWindowController` and `AsciineView` under real AppKit alongside packaged `.saver` host isolation checks. Normal non-Blender development and CI never execute project Python scripts; Blender asset compatibility fixtures live under `Tests/cli/` and run via `make check-ocean-blender` or `make check-ocean-assets`.

For a new scene, start with a small literal geometry or time fixture and a stable seed. Name the suite after its scene or production type and the test after the expected behavior. Use a fixed simulation tick, explicit viewport, backing scale, density, and clock sample where applicable. Use tolerances derived from the expected units, or exact comparisons for identity, replay and packed bytes. Add production factory, layout, and lifecycle coverage wherever the scene has distinct policies. Prefer read-only production values and observable outputs for fixtures. Keep test patterns scene-local until another test needs the same support.

## Metal and host coverage

`make shaders` builds the native libraries in `build/Shaders/`. The Metal suite stages that directory beside its Xcode SwiftPM test executable for the duration of the run. It uses the normal bundle-relative production loader. The Make build includes both the current and legacy variants. The suite verifies both variants load and create pipelines and uses the variant selected by the running OS for rendering.

`make test` uses SwiftPM discovery for all suites and clears `ASCIINE_RUN_METAL`, `ASCIINE_RUN_HOST`, and `ASCIINE_RENDER_BIN` so integration tests stay disabled even when these variables are set in the invoking shell. Gate new integration suites with the matching opt-in and run them through their dedicated target. Those wrappers discover suite identifiers, explicitly enable the required suite and check that every selected test starts, runs without skips, and succeeds. A missing library, device, graphical session, or suite is a failure in required mode. Choose `METAL_TEST_SHADERS=/absolute/path` with `make test-metal` when using a separately prepared directory of canonical libraries.

Use Metal tests for fields that cross the shader ABI, hardware clipping and depth, resolves and compositing, and offscreen resource lifetime. Give each fixture independent frame resources, wait for command completion and check errors before readback. The suite serializes actual draws because Spheres shares its immutable GPU mesh cache. The raytrace `--check-preview` diagnostic renders the asset preview into a Metal texture and exercises its reload and camera logic without launching the preview window.

Use native host tests for AppKit and run-loop behavior. `check-host` exercises CPU and Metal rasterization. `check-raytrace-host` exercises path tracing. Both run as part of `test-host`. The packaged subprocesses load the real signed bundle, attach saver views to unordered windows, run the animation callbacks, require completed-frame counters to advance in preview, full-size and virtual display modes, and construct the configure sheet. The native test processes check AppKit state and observe process-local activation and key/main window notifications between samples. Settings and shared-world registries are isolated by subprocess, with custom plists or ephemeral settings. A focused native test observes the actual canvas model-layer IOSurface identity against the completed frame's render target, including the two-buffer A→B→A sequence in an unordered window. This verifies IOSurface-to-layer handoff. Packaged smoke frame counters alone do not establish publication. Neither check establishes Core Animation compositor presentation or physical scanout; physical presentation and display headroom depend on the real display.

Shared validation readback returns tightly packed mip-0, slice-0 native bytes after a completed Metal blit. It preserves BGRA order and Float16/Float32 bits, strips padded blit rows, and explicitly supports RGBA32Float, RGBA16Float, RGBA8Unorm, BGRA8Unorm, R32Uint, Depth32Float, R8Uint and R8Unorm. Unsupported formats throw before encoding. Raster parity rejects nonfinite covered depth and shaded lighting independently of owner differences; uncovered attributes remain undefined.

Native checks also cover full-size and thumbnail stop/restart, shared-world and viewport lifetime, small-image boundaries, native HUD layout (including a 2× fixture), Ocean Drive reframing, diagnostic controls, sidebar sizing, renderer switches, and settings restored in a fresh unordered window. The foreground smoke covers diagnostic visibility driven by the development controller's timer, which starts when the controller shows its window.

## Visual and throughput verification

Use `make check-reef`, `make check-spheres`, and `make check-ocean-drive` for full parity reports, spanning where supported, and the Ocean Drive capture CLI. Use `make check-snapshot-inspect` for the snapshot inspection CLI. Keep those reports and captures outside ordinary unit tests.

Use `make check-visual VISUAL_SCENE=<scene>` for separate reference-dependent regression checks. Approved references for every scene live under Git-ignored `Tests/visual/reference/<scene>/` and survive `make clean`; `VISUAL_REFERENCE=/path/to/capture` selects an explicit reference. Only the project owner approves or replaces them. Follow the creation, review, comparison and storage workflow in the [visual regression guide](visual-regression.md).

When evaluating native layer-update throughput, build the `before` version as an instrumented `.saver` bundle and keep its path through retries. `make fps-snapshot` preserves the current checkout; to preserve a different commit, run `make saver SAVER_BUILD_MODE=energy` in that checkout. Then run `make check-fps FPS_REFERENCE=/path/to/before.saver` to build and compare the current checkout as `after`, or add `FPS_CANDIDATE=/path/to/after.saver` to compare two already-built bundles. By default each build and backend gets four trials of 5 s warm-up and 12 s measurement at fixed 12:00. For a faster screening pass, set `FPS_WARMUP=5 FPS_DURATION=8 FPS_REPETITIONS=1`; repeat suspicious changes with the defaults for confirmation. Keep settings and machine conditions identical across comparisons, and run both on the same machine with stable displays and a quiet desktop. Keep frame timing and energy measurements separate from correctness. Test native activation, hotplug, and physical monitor arrangements manually when relevant.

The current FPS host supplies measured wall-clock bounds for the telemetry query
and uses monotonic elapsed time for throughput. The runner verifies the settings
on every reported bucket overlapping the measurement interval and requires
contiguous telemetry. The host keeps the scheduler active briefly after
recording the measured update count and elapsed time so the final overlapping
bucket can close. Older FPS artifacts without technique telemetry remain usable
with the isolated raster-default settings.

## Foreground smoke and manual verification

After the desktop owner explicitly authorizes the run, use:

```sh
ASCIINE_FOREGROUND_AUTHORIZED=1 make test-foreground
```

This target checks the real Options sheet or fallback panel, its raster and traced previews, and preview teardown. It also checks development window visibility, app hide/unhide, minimize/restore and close. It sends the system-wide `com.apple.screensaver.willstop` notification to verify that standalone views ignore it. Run from an unlocked desktop with the installed screen saver idle.

Headless fly-camera tests exercise world-space movement, pose persistence and export, scene replacement, reset, and held-input cleanup. The foreground smoke exercises the production local event monitor and pointer capture. The responder probe identifies posted keyboard events by their integer Core Graphics timestamps. W and Escape must be consumed while Space, P, and R must be forwarded. The harness transfers key-window status to a second native window to verify focus-loss release, and checks capture cleanup on restart and close.

The Copy check snapshots readable representations on the general pasteboard and aborts before copying if a representation cannot be read. It restores the saved bytes only while the test's pasteboard change count remains current. This preserves materialized data and cannot recreate the original owner, deferred providers, or file promises. AppKit provides no atomic conditional restore, so another writer can still race the final check and clear.

An exclusive, nonblocking kernel lock at `/private/tmp/asciine-foreground-<uid>.lock` coordinates cooperating foreground processes across worktrees for the same macOS user. On contention, let the other run finish and invoke the target again. The operating system releases the lock when its process exits, including on interruption or crash. Leave the lock file in place so processes always lock the same file. The lock cannot protect against keyboard, pointer, focus or clipboard activity from the desktop owner or unrelated applications. Run with a quiet desktop. The commands used for performance benchmarking are separate opt-in workflows with their own requirements.

Verify physical monitor arrangement, hotplug, system screen saver activation and dismissal, System Settings hosting, and physical HDR/EDR output manually with the owner's permission. `make run-screensaver` installs and selects the built saver and starts the system screen saver. Interactive development, Options, preview and raytrace window commands also use the desktop.

The raytrace `--benchmark-layer` option orders a native window, and `make check-fps` orders its benchmark window outside the desktop bounds. The system saver energy benchmark can replace the installed saver and settings temporarily, activate the screen saver, close System Settings, and post a dismissal key. These are separate from correctness verification.

## Independent rendering expectations

The required Metal suite keeps transfer and transition checks separate from small
independent rendering oracles in `HDRStabilizationTests.swift`. A literal 2×2
cell grid exercises the production ASCII presenter with nonzero origin, clipped
cells, distinct atlas texels and half-float extended-range RGB. Expected pixels
use display-space coverage blending over black; existing linear-light tests
check the separate sRGB transfer contract. A sparse CPU HDR source checks the
15-cell compact glow footprint and energy, normalized atlas bytes and quantized
HUD tint independently of the upload arrays. Upload checks still verify transfer.
The HDR transition matrix requires the requested effective configuration and a
real path tracer for every tracing frame; unsupported required integration
configurations fail explicitly rather than accepting fallback.

The split-grid path-tracing fixture requires the orange sphere's identity at
interior cells on both sides of the display seam before comparing covered depths.
The snapshot inspector CLI fixture decodes its PNG and checks the complete small
owner mask against literal rows, including clipping, orientation, high owner
bytes and background exclusion.

These fixtures establish specific spatial and numerical contracts. Repeated
outputs and CPU/GPU parity remain consistency checks. Offscreen float output does
not establish physical-display EDR behavior, and these tests do not replace
approved visual references or validate every scene's artistic appearance.

## Engine performance

Use [offscreen engine benchmarking](engine-performance.md) for deterministic CPU rasterization, Metal rasterization, and path tracing comparisons. Run `make check-performance` to test the orchestration and result contract without executing performance trials.

## Native build boundary

The package dependency lets benchmark tests share the engine's frame limit, backend, scene choice and instrumentation binding types. Make links the SwiftPM engine archives into the universal saver and compiles the host and instrumented benchmark tools. The native tools depend on their current artifact layout, and the benchmark acquisition path validates the tool's build provenance. Periphery indexes those configurations directly. Any change to saver linking needs its own compatibility experiment for architecture slices, deployment target, loadable bundle, principal class, signing, resources, and telemetry.
