# Asciine

Asciine is a native macOS screensaver for procedural ASCII worlds. Each display runs its own view. Aquarium animates fish, anemones and bubbles in a blue underwater scene. Spheres renders three lit, moving spheres above a dotted plane. Ocean Drive depicts a coastal Art Deco street at blue hour. All three scenes support CPU and Metal GPU rendering.

Asciine originated from [ASCII Reef by a0s](https://github.com/a0s/ascii-reef). Asciine is distributed under the [MIT license](LICENSE).

## Build and install

Asciine runs on macOS 13 or newer. Build it with full Xcode and the Metal toolchain installed. Make uses SwiftPM to compile the saver and render CLI, and handles native Metal compilation, bundle linking, and signing. If Command Line Tools is selected globally, select Xcode for the current shell before running the build. See the [build instructions](docs/scene-organization.md#developing-metal-shaders).

```sh
make saver            # builds the ad-hoc signed build/Asciine.saver for Apple Silicon
make run-standalone   # opens a preview window (also make run)
make run-screensaver  # installs, selects, and starts Asciine in macOS
make install          # installs into ~/Library/Screen Savers/
```

To build for both Apple Silicon and Intel, pass `ARCHS="arm64 x86_64"` to Make. Use `ARCHS=x86_64` for an Intel-only build.

Choose **Asciine** in System Settings → Screen Saver. Open Options to see a live preview while choosing the scene, rendering backend, character size, frame limit, scene status and performance statistics. Use `make uninstall` to remove the installed bundle.

## Terminal controls

```sh
Tools/asciine help
Tools/asciine use
Tools/asciine config show
Tools/asciine config set --scene spheres --backend gpu --cell-scale 0.5 --fps 60 --hud on
Tools/asciine start
```

The selection command updates the macOS wallpaper store and saves a backup beside it. The configuration command prints the settings file path. Asciine stores its own preferences under `Application Support/io.github.alexesprit.asciine/settings.plist` in the host’s Library and starts with Aquarium, CPU rendering and 30 FPS.

`--cell-scale` takes `1` (Normal), `0.75`, `0.5` (Denser), or `0.25`. Smaller characters show more detail. Actual grid dimensions depend on the viewport and pixel rounding. Existing `--density normal` and `--density denser` commands still work.

## Author Blender assets

Ocean Drive ships generated JSON meshes. Edit the Blender sources and regenerate the runtime files using the [asset authoring workflow](docs/ocean-drive.md#edit-ocean-drive-models-in-blender).

## Development and validation

Run `swift test` for headless checks, `make test-metal` for offscreen Metal tests, and `make test-host` for graphical and packaged saver tests. Use `make test-all` to run all three and `make ci` for full verification. The [testing guide](docs/testing.md) covers the full Xcode toolchain, scene filters, fixtures, and reference requirements. Optional Git hooks use Lefthook (`make hooks`).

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
