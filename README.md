# Asciine

Asciine is a native macOS screensaver for procedural ASCII worlds. Each display runs its own view. Aquarium animates fish, anemones and bubbles in a blue underwater scene. Spheres renders three lit, moving spheres above a dotted plane. Ocean Drive depicts a coastal Art Deco street at blue hour. All three scenes support CPU and Metal GPU rendering.

Asciine originated from [ASCII Reef by a0s](https://github.com/a0s/ascii-reef). Asciine is distributed under the [MIT license](LICENSE).

## Build and install

Use macOS 13 or newer and Xcode with the Metal toolchain installed. See the [shader build instructions](docs/scene-organization.md#developing-metal-shaders) if your active developer directory points to Command Line Tools. Run these commands from the checkout.

```sh
make saver       # builds the universal, ad-hoc signed build/Asciine.saver
make run         # preview in a window
make install     # installs into ~/Library/Screen Savers/
```

Choose **Asciine** in System Settings → Screen Saver. Open Options to choose the scene, rendering backend, ASCII density, frame limit, scene status and performance statistics. Use `make uninstall` to remove the installed bundle.

## Terminal controls

```sh
Tools/asciine help
Tools/asciine use
Tools/asciine config show
Tools/asciine config set --scene spheres --backend gpu --density denser --fps 60 --hud on
Tools/asciine start
```

The selection command updates the macOS wallpaper store and saves a backup beside it. The configuration command prints the settings file path. Asciine stores its own preferences under `Application Support/io.github.alexesprit.asciine/settings.plist` in the host’s Library and starts with Aquarium, CPU rendering and 30 FPS.

## Development and validation

Run `make test` or `swift test` for the Swift Testing suites on macOS 14 or newer with a Swift 6 toolchain. Use `swift test --filter TrafficTests` to run one suite. These tests cover Ocean Drive traffic and weather, offline benchmarks, and saver selection with an isolated wallpaper store.

With SwiftLint, Periphery and the Apple toolchain (including `xcrun swift-format`) installed, run `make ci` on a Metal-capable Mac. It runs those suites along with lint, formatting, unused code, saver lifecycle and host loading, and visual checks. The aquarium comparison needs a local release reference. The sphere fixtures are included. Optional Git hooks use Lefthook (`make hooks`).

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
