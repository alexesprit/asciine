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

In independent mode the scene factory takes the scene choice, grid dimensions, cell aspect and seed. The host advances each independent scene on its own callback. In either mode the render scene supplies a camera, composite style and backend adapters. The renderer draws the scene into a grid of ASCII cells. Both backends use the same font atlas and final compositor.

| Backend | Scene adapter | Shared rendering code |
| --- | --- | --- |
| CPU | Submits geometry to the cell buffer and resolves shaded cells into glyphs and colors. | Rasterizes triangles, packs cells, blurs glow and uploads textures. |
| GPU | Supplies the Metal program, prepares each frame, encodes scene draws and binds the scene-specific resolve inputs. | Manages the grid attachments, depth state and render pass, then dispatches glow and HUD work. |

## GPU grid contract

Each draw writes four floating-point attributes and an unsigned tag under depth testing. Tag zero marks uncovered background. Each scene interprets its own attribute values. The resolve pass writes cell and glow-seed textures at slots 0 and 1 and reads attributes, tags and depth at slots 2 through 4.

Aquarium uses separate surface and detail buffers and computes the visible character count for its status line. Spheres uploads its sphere and plane meshes at setup and issues four indexed draws per frame. Both scenes support the view and process performance overlay.

## Spanning Spheres

Select **Spheres** and **Span displays** in Options, or set the mode from the repository root.

```sh
Tools/asciine config set --scene spheres --display-mode shared
Tools/asciine config set --display-mode independent
```

For a local preview, load a layout in the standalone host. Each rectangle contains a separate saver view and render target. The window scales their layers together to fit the desktop. Add `--frames 30` for a hidden smoke test that waits for every viewport.

```sh
make saver build/asciine-host build/asciine-render
build/asciine-host build/Asciine.saver --layout Tests/layouts/laptop.json
build/asciine-render layout Tests/layouts/offset.json build/offset --backend gpu --tick 90 --boundaries
build/asciine-render layout Tests/layouts/vertical.json build/vertical --backend cpu --tick 435 --diagnostics
```

The capture directory contains one PNG at each display's backing resolution, numbered in fixture order, and `combined.png` at one pixel per desktop point. Later fixture entries appear on top in overlaps. Individual captures include the complete overlap. Boundaries are drawn on the combined image. Diagnostics use the regular per-view HUD and its minimum grid size.

### Layout and camera

A fixture is a JSON array of regions. The first display anchors the initial lens at its center. Each record has a stable string `id`, an oriented desktop `frame` as `[[x,y],[width,height]]` in points (positive y up), oriented `pixels` as `[width,height]`, backing `scale` and clockwise `rotation` in degrees. Optional `millimeters` and `refreshHz` describe hardware. Frame and backing sizes already include rotation. The region list preserves holes and overlaps. Its bounding rectangle sizes the preview and combined capture.

Spanning Spheres uses an orthographic camera at 96 desktop points per world unit. Parallel projection gives a sphere the same silhouette and apparent size across the entire desktop, even far from the center monitor. Moving in depth affects occlusion and preserves the mesh lighting. Each viewport converts desktop points to cells using its backing resolution, cell pitch and rounded grid origin. CPU and Metal keep forward distance for depth testing. Independent Spheres retains its perspective lens. A mesh straddling an edge is rasterized separately on each side. Desktop points provide a logical scale. Physical alignment across bezels, angled monitors or differing physical pixel pitches would require calibration.

Each display centers its own integer-pixel glyph grid. Cell centers line up when the desktop pitches and grid phases agree. Different densities, partial edge cells, local glow kernels and background gradients can produce a visible seam even when the geometry agrees. The automated stitched check compares object ownership before compositing.

### World lifetime and content

Previously each render callback advanced a scene whose lifetime depended on the local character grid. Its adapters also captured its camera. Sharing that object would couple simulation speed to callback count and give all targets the same lens. The independent factory still creates an advancing scene for each view. The shared factory creates a world from a layout, and the world supplies a render scene per viewport. Each renderer owns its character grid, projection-dependent adapter, submission resources and HUD. Spheres shares immutable mesh buffers among active Metal adapters on the same device.

A live session samples monotonic elapsed time at 60 ticks per second on the main run loop. Spheres evaluates three analytic trajectories once per revision. The views read the published time and centers on that thread and encode the current constants into their own command buffers. A slow or faster display may skip or repeat a revision. Displays are presented independently. Offscreen capture selects a single tick for the entire arrangement.

The group follows a smooth path between display centers in fixture order, with independent horizontal and vertical motion for each ball. Corners and gaps have ordinary world coordinates. A crossing remains visible wherever a display covers the geometry. A layout change starts the next path at the current offset and preserves the simulation clock.

Native membership is process-local. Identifiable active full-sized views on different screens can start a group during a saver activation. Subsequent views join the group, and a remaining view can continue after a peer leaves. Detached or unidentified screens, isolated hosts and preview views use independent scenes. AppKit screen-change notifications refresh layout metadata. The final participating view releases the timer when it stops or leaves. Host diagnostics and observed processes do not establish a fixed macOS process-per-display contract.

A future aquarium world could use the supplied region list to select visible habitat tiles, seed those tiles with stable reef and fish identities, and retain fish traveling through uncovered space. Layout updates could add newly visible habitat without regenerating established tiles. Each aquarium adapter would then project that common state with its own lens and manage its own render buffers. Population, persistence and reef placement belong in the aquarium scene.
