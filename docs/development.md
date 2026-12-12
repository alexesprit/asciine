# Build and run Asciine

The screensaver targets macOS 13 or later. Build with full Xcode and its Metal toolchain installed. The [testing guide](testing.md) lists the verified toolchain. If Command Line Tools is selected globally, set `DEVELOPER_DIR` for this shell to use full Xcode.

```sh
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
make help
make doctor
make saver
```

`make saver` builds an ad-hoc-signed `build/Asciine.saver` for Apple silicon. Use `make saver ARCHS=x86_64` for Intel or `make saver ARCHS="arm64 x86_64"` for a universal build. Pass the same `ARCHS` to the install or distribution target. `make dmg` packages `build/Asciine.dmg` locally. Blender is optional for ordinary builds and tests because Ocean Drive's exported meshes are checked in.

Run `make bootstrap` to install the Homebrew development tools, set up the locked `uv` development environment (Ruff, Pyright and rumdl), and install Git hooks. For just the hooks, use `make hooks`.

## Platform compatibility

The native `.saver` has a macOS 13 deployment target for both build architectures. The regular SwiftPM package, including the offscreen renderer, targets macOS 14. The saver uses Metal for presentation in both rasterization modes. Path tracing additionally requires macOS 14 or later and a GPU that reports both Metal ray tracing and Apple family 9 support. [Metal path-tracing requirements](scene-rendering.md#select-metal-path-tracing)

Packaged saver smoke tests ran on an Apple M5 Pro with macOS 26.6.2. They exercised CPU and Metal rasterization in Aquarium and path tracing in all three scenes. Intel and earlier macOS versions were outside that runtime test coverage. [Testing guide](testing.md#metal-and-host-coverage)

## Run the screensaver or standalone host

- `make install` installs the bundle into `~/Library/Screen Savers/`. Select **Asciine** under **Other** in Screen Saver settings. On macOS 26 and later, open **System Settings → Wallpaper → Screen Saver → Custom**. `make run-screensaver` installs, selects, and starts it in one step. `make uninstall` removes the installed bundle. [Apple's Screen Saver guide](https://support.apple.com/en-au/guide/mac-help/-mchl4b68853d/mac)
- `make run` (alias `make run-standalone`) opens the working-tree saver in a resizable development window using isolated preferences. Use `⌥⌘S` for the settings sidebar, `⌘R` to restart the simulation, `G` to cycle glyph styles, and `⌃⌘F` to enter full screen. The host uses the same saver view and settings controls as the installed screensaver.
- The development sidebar's [Render Inspector](scene-rendering.md#render-inspector) displays existing frame resources at cell resolution. Select ASCII to return to ordinary presentation.
- The standalone [Spheres Materials controls](scene-rendering.md#edit-spheres-materials) edit individual surfaces in Metal path tracing. The [Lighting controls](scene-rendering.md#edit-spheres-lighting) adjust directional lights and the gradient environment.

## Terminal controls and settings

```sh
Tools/asciine help
Tools/asciine use
Tools/asciine config show
Tools/asciine config show --env development
Tools/asciine config set --scene spheres --backend gpu --cell-scale 0.5 --fps 60 --hud on
Tools/asciine start
```

`Tools/asciine use` updates the macOS wallpaper store and saves a backup beside it. `config show` prints the selected settings file path. `--cell-scale` accepts `1` (Normal), `0.75`, `0.5` (Denser), and `0.25`. Smaller characters fit more cells into the view. The grid dimensions depend on viewport size and pixel rounding. The earlier `--density normal` and `--density denser` options still work.

- The installed screensaver and `Tools/asciine config` or `Tools/asciine options` use production settings by default. Production settings live under `Application Support/io.github.alexesprit.asciine/settings.plist` in the host's Library, inside the `legacyScreenSaver` container on macOS 14 and later. The defaults include Aquarium, CPU rasterization, and a 30 FPS limit.
- The interactive standalone host uses development settings by default, under `~/Library/Application Support/io.github.alexesprit.asciine/development/settings.plist`. Use `--env production` on the host or `--env development` on the CLI to select the other environment. Both accept `--settings PATH` for a custom plist.
- The standalone diagnostic modes `--frames`, `--preview`, `--layout`, and `--options` use temporary settings unless `--env` or `--settings` is supplied. `--fps-trial` requires an isolated `CFFIXED_USER_HOME`.

## Capture and verify

Use `make frame` for a quick PNG. For scene controls, offscreen capture, and multi-display fixtures, see the [rendering guide](scene-rendering.md). The [showcase capture guide](media/README.md) records how the README media was made. For code quality checks and test suites, see [Testing Asciine](testing.md). The [visual regression guide](visual-regression.md) explains reference fixtures and comparisons.

For routine CPU and GPU engine comparisons, use the [offscreen performance workflow](engine-performance.md). For native layer-update throughput, preserve a reference with `make fps-snapshot`, then run `make check-fps FPS_REFERENCE=path/to/Asciine.saver`. See the [host measurement conditions](testing.md#visual-and-throughput-verification) and the separate [energy benchmark](energy-benchmark.md).
