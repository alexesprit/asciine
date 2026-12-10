# Asciine

Asciine is an experimental real-time ASCII rendering engine and a native macOS screensaver. It renders animated 3D scenes on a grid of characters. Each cell gets its own glyph and color from the scene's geometry and lighting, without first rendering a full-resolution image to turn into text.

CPU rasterization · Metal GPU rasterization · Hardware-accelerated path tracing

## Scenes

### Aquarium

![A clownfish among pink anemone tentacles in turquoise water](docs/media/aquarium.png)

A clownfish weaves through a swaying sea anemone while bubbles and suspended particles drift upward. The water and lighting change with the time of day.

https://github.com/user-attachments/assets/37f89e2e-f918-4566-8c65-a33375f24542

### Spheres

![Orange, blue, and yellow spheres reflected in a dark dotted floor](docs/media/spheres.png)

Three slowly drifting spheres make it easy to see what path tracing adds. Look for their reflections in one another and in the dotted floor.

https://github.com/user-attachments/assets/d203f885-42fa-40ae-8ecb-ce5b3e8c7dfb

### Ocean Drive

![Neon Art Deco hotels and palm silhouettes beneath a violet sky](docs/media/ocean-drive.png)

Traffic passes a row of palm-lined Art Deco hotels. The clip starts at dusk and cuts to a midnight downpour, when neon, street lamps, and headlights catch on the wet road.

https://github.com/user-attachments/assets/88a5b8a9-e4a4-4691-92bb-478a9cf8bbbe

## Rendering and display

All three scenes support CPU software rasterization, Metal GPU rasterization, and hardware-accelerated Metal path tracing on supported Macs. Each renderer works at character-grid resolution before Asciine draws the glyphs and glow. Path tracing requires macOS 14 or later and a GPU with Metal ray tracing and Apple family 9 support, such as the M3. [Metal path-tracing requirements](docs/scene-rendering.md#select-metal-path-tracing)

Each display can run its own view. Spheres also has a **Span displays** mode that shares one world across participating displays. Options let you adjust character size and the frame-rate limit. Aquarium and Ocean Drive have time-of-day controls, and Ocean Drive adds animated weather and traffic.

Ocean Drive's buildings, vehicles, and street assets can be edited in Blender, exported, and previewed in Asciine as you work. [Blender asset workflow](docs/scenes/ocean-drive.md#edit-ocean-drive-models-in-blender)

## Install on macOS

The screensaver targets macOS 13 or later on Metal-capable Macs. The build supports Apple silicon (`arm64`) and Intel (`x86_64`). Packaged runtime checks were run on Apple silicon with macOS 26.6.2. [Compatibility details](docs/development.md#platform-compatibility)

Prebuilt releases are currently unavailable. Build from source with full Xcode and its Metal toolchain installed.

```sh
git clone https://github.com/alexesprit/asciine.git
cd asciine
make install ARCHS="$(uname -m)"
```

In **System Settings**, open **Screen Saver**. On macOS 26 and later, go to **Wallpaper → Screen Saver → Custom**. Select **Asciine** under **Other**, then open **Options** to choose a scene, renderer, character size, and frame-rate limit. To try it in a resizable standalone window, use `make run ARCHS="$(uname -m)"`. [Build and run guide](docs/development.md)

## Project status

Asciine began with an effort to improve the ASCII Reef aquarium screensaver and grew into a place to experiment with computer graphics, GPU programming, and what animated ASCII can look like. The native screensaver is usable today, and the scenes and rendering techniques are still evolving.

## Contribute

We're looking for people who want to help shape Asciine's visual identity. Much of the work so far has gone into the renderer. We'd like help designing environments, composing scenes, choosing lighting and color palettes, and making ASCII glyphs expressive and readable.

You don't need to program to contribute. Concept sketches, visual references, paintovers, stylized low-poly Blender assets, ideas for new animated scenes, and thoughtful critiques are all welcome. Graphics programming, rendering experiments, and testing or compatibility reports are welcome too.

Start by sharing an idea, a sketch, or something you noticed in a [GitHub issue](https://github.com/alexesprit/asciine/issues/new).

## Development

- [Build, run, and configure Asciine](docs/development.md)
- [Scene organization](docs/scene-organization.md) and [rendering and capture](docs/scene-rendering.md)
- [Blender asset authoring and live preview](docs/scenes/ocean-drive.md#edit-ocean-drive-models-in-blender)
- [Testing](docs/testing.md) and [visual regression](docs/visual-regression.md)
- [Engine performance](docs/engine-performance.md), [native host throughput](docs/testing.md#visual-and-throughput-verification), and [energy benchmarking](docs/energy-benchmark.md)

## Credits and license

Asciine grew out of [ASCII Reef by a0s](https://github.com/a0s/ascii-reef). It is distributed under the [MIT license](LICENSE).
