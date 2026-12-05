# Scene rendering

Asciine renders Aquarium and Spheres through the same ASCII grid and compositor. Aquarium animates fish, anemones and bubbles. Spheres draws three moving instances of a single sphere mesh above a ground plane. Its fixed camera and directional light make geometry and shading differences easy to see.

![Spheres on the GPU at simulation tick 435](../Tests/visual/spheres/gpu-spheres-435.png)

## Select and capture a scene

Aquarium is the default. To run Spheres with the GPU backend, select it in the screensaver Options or use the configuration CLI.

```sh
Tools/asciine config set --scene spheres --backend gpu
```

The offscreen tool accepts its own scene and backend arguments. These commands render one frame at 7.25 seconds, check CPU/GPU parity, and capture snapshots in a new directory.

```sh
make build/asciine-render
build/asciine-render --scene spheres --backend gpu --times 7.25 --out build/spheres.png
build/asciine-render --scene spheres --compare
build/asciine-render snapshot capture build/sphere-snapshots local --scene spheres
```

Run `make check-spheres` to compare both backends against the committed fixtures at ticks 90, 435 and 900. For Aquarium references and stage tolerances, see the [visual regression guide](visual-regression.md).

## Scene and backend responsibilities

The scene factory takes the scene choice, grid dimensions, cell aspect and seed. Each scene advances its simulation and supplies a camera, composite style and backend adapters. The renderer draws the scene into a grid of ASCII cells. Both backends use the same font atlas and final compositor.

| Backend | Scene adapter | Shared rendering code |
| --- | --- | --- |
| CPU | Submits geometry to the cell buffer and resolves shaded cells into glyphs and colors. | Rasterizes triangles, packs cells, blurs glow and uploads textures. |
| GPU | Supplies the Metal program, prepares each frame, encodes scene draws and binds the scene-specific resolve inputs. | Manages the grid attachments, depth state and render pass, then dispatches glow and HUD work. |

## GPU grid contract

Each draw writes four floating-point attributes and an unsigned tag under depth testing. Tag zero marks uncovered background. Each scene interprets its own attribute values. The resolve pass writes cell and glow-seed textures at slots 0 and 1 and reads attributes, tags and depth at slots 2 through 4.

Aquarium uses separate surface and detail buffers and computes the visible character count for its status line. Spheres uploads its sphere and plane meshes at setup and issues four indexed draws per frame. Both scenes support the view and process performance overlay.
