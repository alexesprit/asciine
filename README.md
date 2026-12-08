# Asciine

Asciine is a native macOS screensaver for procedural ASCII worlds. Each display runs its own view. Aquarium animates fish, anemones and bubbles in a blue underwater scene. Spheres renders three lit, moving spheres above a dotted plane. Ocean Drive depicts a coastal Art Deco street at blue hour. All three scenes support CPU and Metal GPU rendering.

Asciine originated from [ASCII Reef by a0s](https://github.com/a0s/ascii-reef). Asciine is distributed under the [MIT license](LICENSE).

## Build and install

Asciine runs on macOS 13 or newer. Build it with full Xcode and the Metal toolchain installed. Make uses SwiftPM to compile the saver engine and developer tools, and handles native Metal compilation, bundle linking, and signing. If Command Line Tools is selected globally, select Xcode for the current shell before running the build. See the [build instructions](docs/scene-organization.md#developing-metal-shaders).

```sh
make help             # list supported development commands
make bootstrap        # install Homebrew dev tools (Brewfile), Python dev venv, and Git hooks
make doctor           # check required and optional prerequisites
make saver            # build the ad-hoc signed build/Asciine.saver for Apple Silicon
make run              # open the interactive standalone development app (isolated dev settings)
make run-screensaver  # install, select, and start Asciine as the system screensaver
make install          # install into ~/Library/Screen Savers/
make dmg              # build distributable build/Asciine.dmg
```

To build for both Apple Silicon and Intel, pass `ARCHS="arm64 x86_64"` to Make. Use `ARCHS=x86_64` for an Intel-only build.

`make run` (alias `make run-standalone`) runs the local working-tree saver in a resizable development window with a toggleable settings sidebar (`⌥⌘S`), simulation restart (`⌘R`), glyph-style cycling (`G`), and full-screen mode (`⌃⌘F`). It shares the production `AsciineView` and settings controls while keeping standalone host lifecycle and development preferences isolated from the installed system screensaver.

Settings defaults by entry point:

- `make run` / `build/asciine-host` (interactive development app): `development` settings (override with `--env production` or `--settings PATH`).
- `Tools/asciine config` / `Tools/asciine options` / installed screensaver: `production` settings (override CLI with `--env development` or `--settings PATH`).
- `build/asciine-host` automated and diagnostic modes (`--frames`, `--preview`, `--layout`, `--options`): isolated ephemeral settings cleaned up on exit unless `--env` or `--settings` is passed (`--fps-trial` requires an isolated `CFFIXED_USER_HOME`).

For the installed production screensaver, choose **Asciine** in System Settings → Screen Saver. Open Options to see a live preview while choosing the scene, rendering backend, character size, frame limit, scene status and performance statistics. Use `make uninstall` to remove the installed bundle.

## Terminal controls

```sh
Tools/asciine help
Tools/asciine use
Tools/asciine config show
Tools/asciine config show --env development
Tools/asciine config set --scene spheres --backend gpu --cell-scale 0.5 --fps 60 --hud on
Tools/asciine start
```

The selection command updates the macOS wallpaper store and saves a backup beside it. The configuration command prints the settings file path and targets the production system screensaver by default (`--env production`). Pass `--env development` to inspect or update the standalone development app's isolated preferences, or `--settings PATH` for a custom plist.

Production preferences live under `Application Support/io.github.alexesprit.asciine/settings.plist` in the host's Library (inside the `legacyScreenSaver` container on macOS 14+). Development preferences live under `~/Library/Application Support/io.github.alexesprit.asciine/development/settings.plist`. Asciine starts with Aquarium, CPU rendering and 30 FPS.

`--cell-scale` takes `1` (Normal), `0.75`, `0.5` (Denser), or `0.25`. Smaller characters show more detail. Actual grid dimensions depend on the viewport and pixel rounding. Existing `--density normal` and `--density denser` commands still work.

## Author Blender assets

Ocean Drive ships generated JSON meshes. Edit the Blender sources and regenerate the runtime files using the [asset authoring workflow](docs/scenes/ocean-drive.md#edit-ocean-drive-models-in-blender). Blender is optional for ordinary builds, tests, and code-quality checks.

## Development and validation

Run `swift test` or `make test` for headless checks, `make test-metal` for offscreen Metal tests, and `make test-host` for graphical and packaged saver tests. Use `make test-all` to run all three, `make lint`, `make format`, and `make typecheck` for Swift and Python quality checks, and `make ci` for full verification. The [testing guide](docs/testing.md) covers the full Xcode toolchain, scene filters, fixtures, and reference requirements. Optional Git hooks use Lefthook (`make hooks`).

```sh
make frame
make build/asciine-render
build/asciine-render --scene aquarium --compare
build/asciine-render --scene spheres --backend gpu --times 7.25 --out build/spheres.png
make check-spheres
make check-visual
```

For deterministic CPU/GPU captures, fixture thresholds and the owner-managed reference workflow, see [visual regression](docs/visual-regression.md). The [scene guide](docs/scene-rendering.md) describes both backends.

Use `make fps-snapshot` before a performance change and `make check-fps FPS_REFERENCE=path/to/Asciine.saver` afterward to compare local throughput. See the [development instructions](AGENTS.md) for measurement conditions. Run `make benchmark-tool` to build the separate energy benchmark, or `make check-benchmark` for its offline tests. The [benchmark guide](docs/energy-benchmark.md) covers instrumented builds, hardware requirements and report interpretation.
