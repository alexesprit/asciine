# Scene rendering

Asciine scenes share the ASCII grid, font atlas, and compositor. Each scene owns its world state, camera, and rendering adapters.

## Scene and backend responsibilities

For source locations and type names, see the [scene organization guide](scene-organization.md).

In independent mode the scene factory takes the scene choice, grid dimensions, cell aspect and seed. The host advances each independent scene on its own callback. In either mode the render scene supplies a camera, composite style and backend adapters. The renderer draws the scene into a grid of ASCII cells. For scenes with procedural skies, `SkyField` owns physical environmental radiance and cloud transmittance, `ASCIISky` resolves uncovered sky cells into ASCII glyphs and colors inside CPU raster, Metal raster, and Metal path-tracing resolve (`TraceScene.presentationSky`), and the compositor renders only the continuous backdrop gradient, surface backing, glow, and glyph atlas. The compositor draws status and performance glyphs after the scene blur.

| Backend | Scene adapter | Shared rendering code |
| --- | --- | --- |
| CPU | Submits geometry to the cell buffer and resolves shaded cells into glyphs and colors. | Rasterizes triangles, packs cells, blurs glow and uploads textures. |
| GPU | Supplies the Metal program, prepares each frame, encodes scene draws and binds the scene-specific resolve inputs. | Manages the grid attachments, depth state and render pass, then dispatches glow and HUD work. |

## GPU grid contract

Each draw writes four floating-point attributes and an unsigned tag under depth testing. Tag zero marks uncovered background. Each scene interprets its own attribute values. The resolve pass writes cell and glow-seed textures at slots 0 and 1 and reads attributes, tags and depth at slots 2 through 4.

Spheres, for example, uploads its sphere and plane meshes at setup and issues four indexed draws per frame.

## Simulation time

The host advances live state before the adapters draw it. Stateful live scenes cap elapsed time at six ticks per callback before applying the standalone playback rate. Independent Spheres scales the full elapsed time. Shared Spheres evaluates its scheduled tick directly. Offscreen capture advances the scene explicitly. Reef and independent Spheres restart their Float clocks after six hours to limit precision loss.

## Settings lifetime

Each saver activation snapshots its settings when animation starts and uses that snapshot for rendering and scene construction until the activation ends. The active saver does not poll the settings file; changes take effect on the next activation. The standalone development host refreshes the snapshot and recreates its scene after a settings control change or an explicit restart. Settings previews refresh live.

The standalone window's Playback section applies a session-only renderer override, pause, and speed to the independent preview across scene changes. The Saved renderer choice restores the requested settings and the usual capability fallback. Ocean Drive's diagnostic controls apply its civil-time, weather, and celestial overrides when Ocean Drive is active. Playback controls require a standalone host and saver bundle from matching builds.

**Trace Samples** selects 1, 2, 4, 8 or 16 fresh samples per cell without changing saved preferences. It applies only to path tracing; rasterization reports the request as inactive. The sidebar and trace HUD show effective spp and temporal mode. Requested bounded history resolves explicitly to off at 8/16 spp, with the reason displayed. Returning to 1/2/4 restores bounded history. A changed effective configuration waits for pending GPU work and recreates only the tracer/history, preserving the scene and camera. Re-selecting the same configuration preserves history. **Reset Playback** restores the four-spp preset.

## Select and capture a scene

Aquarium is the default. For local interactive development, run `make run` to open the standalone development app with isolated development settings and live controls. For the installed production screensaver, select options in System Settings → Screen Saver → Options or use the configuration CLI (pass `--env development` to target the development app's settings).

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

For a tighter character grid, add `--cell-scale 0.75`, `0.5`, or `0.25` to a single-view render or a `raytrace` run. The legacy `--denser` flag selects `0.5`. The `--compare` command uses fixed grid fixtures.

Snapshot capture requires a new directory and writes both backends' intermediate stages and composites at three fixed ticks. Use a fixed seed and explicit simulation time to repeat a capture. See the [visual regression guide](visual-regression.md) for fixture settings and tolerances.

![Spheres on the GPU at simulation tick 435](../Tests/visual/spheres/gpu-spheres-435.png)

## Display modes

Independent mode gives each view its own scene. In shared mode, participating views render the same world through separate cameras and draw resources. Spheres supports both modes. To try shared mode, select **Spheres** and **Span displays** in Options or use the configuration CLI.

```sh
Tools/asciine config set --scene spheres --display-mode shared
Tools/asciine config set --display-mode independent
```

For a local preview, load a layout in the standalone host. Each rectangle contains a separate saver view and render target. The window scales their layers together to fit the desktop. Diagnostic modes (`--layout`, `--preview`, `--options`, `--frames`) use isolated ephemeral settings by default; pass `--env development` or `--settings PATH` to use persisted settings. Add `--frames 30` for a hidden smoke test that waits for every viewport.

```sh
make saver build/asciine-host build/asciine-render
build/asciine-host build/Asciine.saver --layout Tests/layouts/laptop.json
build/asciine-render layout Tests/layouts/offset.json build/offset --backend gpu --tick 90 --boundaries
build/asciine-render layout Tests/layouts/vertical.json build/vertical --backend cpu --tick 435 --diagnostics
```

The capture directory contains one PNG at each display's backing resolution, numbered in fixture order, and `combined.png` at one pixel per desktop point. Later fixture entries appear on top in overlaps. Individual captures include the complete overlap. Boundaries are drawn on the combined image. Diagnostics use the regular per-view HUD and its minimum grid size.

### Layout and camera

A fixture is a JSON array of regions. The first display anchors the initial lens at its center. Each record has a stable string `id`, an oriented desktop `frame` as `[[x,y],[width,height]]` in points (positive y up), oriented `pixels` as `[width,height]`, backing `scale` and clockwise `rotation` in degrees. Optional `millimeters` and `refreshHz` describe hardware. Frame and backing sizes already include rotation. The region list preserves holes and overlaps. Its bounding rectangle sizes the preview and combined capture.

Each viewport converts desktop points to cells using its backing resolution, cell pitch, and grid origin. A mesh straddling an edge is rasterized in each viewport. Cell centers line up when desktop pitches and grid phases agree. Differences in density, partial edge cells, glow, and backgrounds can produce seams. The stitched check compares object ownership before compositing.

Spheres uses an orthographic lens for spanning, so a sphere keeps the same apparent size across the desktop. Its independent views use a perspective lens. [Spheres world implementation](../Sources/Asciine/Spheres/World/SpheresWorld.swift)

### World lifetime and content

A shared live session samples monotonic elapsed time at 60 ticks per second on the main run loop. The world publishes one revision for the participating views. Displays present independently and may skip or repeat a revision. Offscreen capture selects a single tick for the entire arrangement.

Native membership is process-local. Identifiable active full-sized views on different screens can start a group during a saver activation. Subsequent views join the group, and a remaining view can continue after a peer leaves. Detached or unidentified screens, isolated hosts and preview views use independent scenes. AppKit screen-change notifications refresh layout metadata. The final participating view releases the timer when it stops or leaves. Host diagnostics and observed processes do not establish a fixed macOS process-per-display contract.

## Select Metal path tracing

In Options, select **GPU** and **Path tracing** for Spheres or Ocean Drive.
The path-tracing preset uses four fresh samples per cell, two bounces,
bounded temporal accumulation and adaptive glyph stabilization. The saver
uses the existing density and frame limit.

```sh
Tools/asciine config set --scene spheres --backend gpu --technique path-tracing
Tools/asciine config show
make build/asciine-render
build/asciine-render --scene spheres --backend gpu --technique path-tracing \
  --times 7.25 --out build/spheres-trace.png
```

Path tracing requires macOS 14 or later, Metal ray tracing and an Apple9
GPU family. When a stored request is unavailable, the saver uses
rasterization on the selected backend and reports the reason. The Options
pane and config CLI show the effective technique. The capture tool reports
an unsupported request as an error. Rasterization is the default when no
technique is configured.

Standalone `--technique path-tracing` renders follow the saver preset.
See the [temporal accumulation guide](temporal-accumulation.md) for history
behavior, diagnostic captures, benchmarks, and verification.

### Static area lights

The scene supplies placed geometry, material semantics, and lighting schedules. Its path tracing adapter converts those materials, applies the schedule to emission, and marks meshes for explicit light sampling with `TraceMesh.samplesEmission`. Each marked mesh requires one static instance with a positive-determinant transform. The shared tracer validates the instance and builds the area-light distribution from the emissive faces, weighted by emitting area and luminance in the default mode.

`TraceEmission.angular` optionally modulates emitted radiance with a normalized directional lobe; absent profiles remain Lambertian. A mesh-local preferred tangent and the actual geometric normal define the emission frame. Explicit samples cache the world tangent; surface hits use the current instance transform. All emission paths use the same angular evaluation. The projected hemisphere integral remains pi, so fixed area and base radiance preserve total emitted power without changing the global light CDF, area-to-solid-angle PDF or MIS. Directional profiles currently require one-sided, non-deforming, positive-determinant geometry and a nondegenerate tangent on each emitting face. Invalid parameters or frames are rejected during preparation/update.

An appearance update can change which faces emit and refresh the light distribution without rebuilding geometry. Emissive faces on unregistered meshes can still contribute when a path hits them. Run `make check-raytrace` to verify the area-light fixtures.

## Scene references

- [Ocean Drive](scenes/ocean-drive.md) covers a headless traffic and weather model shared by the CPU and Metal adapters, plus Blender asset authoring and Asset Preview.
- [Testing](testing.md#visual-and-throughput-verification) lists parity, snapshot, and host checks for the supported scenes.
