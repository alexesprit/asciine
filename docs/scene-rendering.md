# Scene rendering

Asciine scenes share the ASCII grid, font atlas, and compositor. Each scene owns its world state, camera, and rendering adapters.

## Scene and backend responsibilities

The scene supplies its effective camera, composite style and backend adapters. The host advances the scene before rendering. In the CPU path it calls `SceneRenderer.renderCPU` before `draw`. In both Metal paths, `draw` prepares and encodes the frame. All three paths end at `SceneRenderer.finish`, which encodes presentation and commits the Metal command buffer. See the [native host](../Sources/Asciine/Host/AsciineView.swift), [shared renderer](../Sources/Asciine/Rendering/Renderer.swift), and [scene organization guide](scene-organization.md).

## Render Inspector

The standalone development sidebar can display a frame's existing intermediate resources at native cell resolution. ASCII is the default. The view and display controls belong to the standalone session. The screensaver, Options and thumbnail previews, virtual display layout, and ordinary offscreen tools use the existing ASCII presentation.

| View | CPU raster | Metal raster | Metal path tracing |
| --- | --- | --- | --- |
| ASCII | Yes | Yes | Yes |
| Packed Cell RGB | Yes | Yes | Yes |
| Blurred Glow | Yes | Yes | Yes |
| Surface Coverage | — | Winning surface tags | Tagged primary hits |
| Forward Depth | — | Reversed depth and the current frame's mapping | When the normal/depth guide exists |
| Shading Normals | — | — | When the normal/depth guide exists |
| Pre-spatial Surface Radiance | — | — | Surface transport pass |
| Post-spatial Surface Radiance | — | — | Surface transport with a distinct filtered result |

- **Packed Cell RGB** displays the color payload supplied to composition, including edits already in the grid from overlays and HUD. The glyph byte is ignored. **Blurred Glow** displays the final grid-resolution RGB before viewport interpolation and composition strength. Both views retain the effective scene's source color domain. Linear-light payloads use the sRGB transfer function once. Display-space payloads are shown directly. Both are bounded to SDR, including when the target is extended sRGB.
- **Surface Coverage** is a binary full-width tag test. White marks a raster winner or a tagged primary hit, and black marks an uncovered cell. A trace tag can be present without valid surface transport. Sky and volume contributions are separate from this mask, and ordinary glyph ink is independent of coverage.
- **Forward Depth** maps camera-forward depth in scene units from white at 0 to black at the selected far endpoint or beyond. The default far endpoint is 100 and the control spans 1–1000 scene units. Raster decoding uses the current perspective or orthographic mapping and preserves visibility depth bias on details. Trace guide depth is hit distance projected onto the camera forward axis. **Shading Normals** maps signed world-space shading XYZ to RGB with `0.5 * XYZ + 0.5`. For both guide views, purple marks invalid cells. The guide describes tagged hits and has its own validity independent of the transport gate.
- **Surface Radiance** displays the stored `RGB * W` as unexposed scene-linear surface contribution. Sky lighting that reaches a surface can contribute to these planes. The primary background sky and volumetric in-scatter are resolved separately. Pre-spatial radiance reflects the active temporal and sampling policy. Post-spatial uses the actual filtered plane when available. Both views share an independent EV control, default 0, with gain `2^EV`, a fixed peak-based highlight shoulder, and sRGB encoding.

Inspection replicates each native grid cell across its backing pixels, including partial edge cells. Out-of-grid pixels are opaque neutral gray. The ordinary pipeline still encodes sampling, history, resolve, overlays and glow before the Inspector can draw. Requests apply on the next scheduled render, and pausing simulation retains ordinary rendering and sampling behavior. When a view is unavailable, the sidebar keeps the selection and reports ASCII as the effective view for the completed frame.

The displayed view and legend describe the last published surface. After a rendering configuration change, capability labels wait for a successful frame from that configuration. If the frame fails, the sidebar reports that failure while the last surface remains visible.

The renderer resolves sources from the frame it just encoded. Texture ownership stays with the existing producers. The presentation encoder lazily prepares a matching diagnostic pipeline before opening the target. A diagnostic setup failure falls back to ASCII on the same command buffer, and effective state is published with the completed IOSurface. Successful inspection frames omit ASCII composition timing. No guide, filtered output, extra render, or readback is triggered by selecting a view. See the [frame selection](../Sources/Asciine/Rendering/Renderer.swift), [presentation encoder](../Sources/Asciine/ASCII/ASCIIPresenter.swift), and [visualization shader](../Sources/Asciine/ASCII/Inspection.h).

## Follow a Spheres frame

Start at `SpheresScene`. Its adapters use the same indexed unit sphere and ground plane. Each sphere's radius and center give its object-to-world transform, and the effective camera projects the world geometry onto the cell grid. See the [scene entry point](../Sources/Asciine/Spheres/SpheresScene.swift), [shared unit sphere](../Sources/Asciine/Geometry/UnitSphere.swift), [scene ground plane](../Sources/Asciine/Spheres/Geometry/SpheresGroundMesh.swift), and [camera](../Sources/Asciine/Rendering/Camera.swift).

| Path | Execution order and intermediate data | Source |
| --- | --- | --- |
| CPU rasterization | `SpheresCPU.render` draws posed triangles through `CameraRaster`. `CellBuffer.tri` tests coverage at cell centers and retains the nearest depth, owner and interpolated attributes. Spheres resolves the winning color and light to glyph and RGB. `CPUGrid.pack` packs the cell and blurs glow before upload. | [Scene adapter](../Sources/Asciine/Spheres/Rendering/SpheresCPU.swift) · [Projection and clipping](../Sources/Asciine/Rendering/CameraRaster.swift) · [Software rasterizer](../Sources/Asciine/Rendering/CellBuffer.swift) · [Packing](../Sources/Asciine/Rendering/CPUGrid.swift) |
| Metal rasterization | `SpheresGPU` creates the `sphere_vertex`, `sphere_fragment`, and `sphere_resolve` pipelines. `SphereDraws.encode` binds the projection, mesh and object data and issues the indexed draws. The raster pass writes attributes, tags and reversed depth. The resolve kernel writes glyph/color and glow seeds. `MetalRasterizer` dispatches the blur and then writes any grid HUD glyphs. | [Pipelines](../Sources/Asciine/Spheres/Rendering/SpheresGPU.swift) · [Draw bindings](../Sources/Asciine/Spheres/Rendering/SphereDraws.swift) · [Shader stages](../Sources/Asciine/Spheres/Rendering/Shaders/Spheres.metal) · [Pass order](../Sources/Asciine/Rendering/MetalRasterizer.swift) |
| Metal path tracing | `makeTraceInput` supplies meshes, material records, instance transforms and lighting. `TraceAcceleration` prepares or updates the mesh and instance structures. `PathTracer.encode` dispatches `path_trace_v3`, optional `path_temporal_v2`, and `path_resolve_v3`, then an active scene overlay and glow blur. See the trace data flow below. | [Spheres trace adapter](../Sources/Asciine/Spheres/Rendering/SpheresTrace.swift) · [Acceleration structures](../Sources/Asciine/Rendering/PathTracing/TraceAcceleration.swift) · [Pipeline creation and dispatch](../Sources/Asciine/Rendering/PathTracing/PathTracer.swift) |

The raster paths use the interpolated vertex illumination to select a glyph from Spheres' ramp. The ground has a fixed dot. The trace path derives ordinary glyphs from resolved radiance and keeps the material's fixed ground glyph. All three paths use the same presentation contract. Packed cell RGB carries glyph color and alpha carries the atlas index. `ASCIIPresenter` binds the cells, atlas, blurred glow, and optional coverage. The compositor looks up the atlas mask at display-pixel resolution and blends the glyph over the backdrop and glow. See [Metal cell packing](../Sources/Asciine/Rendering/Shaders/Grid.h), [presenter bindings](../Sources/Asciine/ASCII/ASCIIPresenter.swift), and [ASCII compositor](../Sources/Asciine/ASCII/ASCII.metal).

For procedural skies, `SkyField` evaluates environmental radiance and cloud transmittance. Raster resolve and trace resolve use `ASCIISky` for sky glyphs on uncovered cells. The trace scene can supply a presentation sky independently of its transport sky. See [sky field](../Sources/Asciine/Rendering/SkyField.swift), [sky glyph selection](../Sources/Asciine/Rendering/ASCIISky.swift), and [trace inputs](../Sources/Asciine/Rendering/PathTracing/TraceScene.swift).

### Edit Spheres materials

In the standalone host, select **Spheres**, choose **Path Trace** in **Playback**,
then select **Ground**, **Coral Sphere**, **Blue Sphere**, or **Gold Sphere** in
**Materials**. Each surface has independent settings.

- **Authored Default** restores the original scene material. **Reset Selected**
  and **Reset All** restore the selected surface or all four surfaces.
- **Diffuse** edits linear RGB pigment.
- **Legacy Mirror/Diffuse** edits linear RGB pigment and the probability of an
  ideal mirror bounce. The remaining probability selects diffuse scattering.
- **Isotropic GGX** edits perceptual roughness and linear RGB Fresnel F0.
  Each control spans zero to one. The existing presentation pigment is retained
  independently of F0 and still supplies the glyph illumination reference.
  GGX is reflection-only with single scattering. See the [GGX section](#isotropic-ggx)
  for the roughness mapping and narrow-lobe precision limit at grazing angles.
- **Diffuse + GGX** edits linear RGB diffuse pigment, perceptual roughness, and
  linear RGB Fresnel F0. The pigment contributes to reflected radiance, and
  zero roughness keeps a finite diffuse response alongside ideal specular
  reflection. See [Diffuse + GGX](#diffuse--ggx).

The sidebar shows requested parameters. It confirms application when a
completed path-traced frame uses that revision. CPU and Metal rasterization
show the authored raster materials while retaining any pending edits. Switching
scenes ends the material session. Restarting Spheres, resizing, and changing
renderers or sample counts preserve the current requests. Session overrides
are held in memory in the standalone view.

Use **Pause** with a stationary camera to compare materials under fixed
geometry. The Fly Camera, density, trace-sample controls, and Render Inspector
continue to work. Continuous slider movement can temporarily increase noise
because each effective change starts a new accumulation. Let the material
settle to see the result with normal accumulation.

### Trace data flow

1. `path_trace_v3` casts a primary ray through each cell center. `intersectSurface` reconstructs the surface from the Metal hit, mesh attributes, and instance records. The kernel evaluates directional and spot lighting and emission at the primary hit. `samplePathRadiance` adds explicit area-light samples and contributions reached through path continuation. See the [Metal camera basis](../Sources/Asciine/Rendering/Shaders/Camera.h), [trace shader](../Sources/Asciine/Rendering/PathTracing/Shaders/PathTrace.metal), and [area-light sampler](../Sources/Asciine/Rendering/PathTracing/Shaders/PathTraceAreaLights.h).
2. With bounded history, the trace kernel writes a `TemporalFrame` and the temporal kernel reprojects and blends sampled radiance. Without bounded history, the trace kernel writes the resolve attributes directly. Their RGB times W reconstructs linear radiance. The packed material texture carries the material in its low 16 bits and the instance slot in its high 16 bits. See [temporal shader](../Sources/Asciine/Rendering/PathTracing/Shaders/PathTraceTemporal.h) and [history contract](temporal-accumulation.md#rendering-contract).
3. `path_resolve_v3` optionally filters sampled radiance, maps exposed color, and selects a glyph. Optional glyph hysteresis uses the previous choice at the same cell. The resolved cells and glow seeds then feed presentation. See [trace resolve](../Sources/Asciine/Rendering/PathTracing/Shaders/PathTraceResolve.h) and [Swift upload layouts](../Sources/Asciine/Rendering/PathTracing/TraceUniforms.swift).

### Graphics source index

| Algorithm | Source and consumer |
| --- | --- |
| Projection, cell rays and depth | [Swift camera and homogeneous projection](../Sources/Asciine/Rendering/Camera.swift), [Metal rays and forward-depth reconstruction](../Sources/Asciine/Rendering/Shaders/Camera.h), and [Metal depth encoding](../Sources/Asciine/Rendering/Shaders/RasterDepth.h). |
| Raster clipping and lighting | [CPU view clipping](../Sources/Asciine/Rendering/CameraRaster.swift) feeds [cell coverage, barycentrics and depth](../Sources/Asciine/Rendering/CellBuffer.swift). See Ocean Drive's [perspective interpolation](../Sources/Asciine/OceanDrive/Rendering/OceanDriveRasterInterpolation.swift), [CPU resolve](../Sources/Asciine/OceanDrive/Rendering/OceanDriveCPUResolve.swift), [Metal bindings](../Sources/Asciine/OceanDrive/Rendering/OceanDriveGPU.swift) and [raster shaders](../Sources/Asciine/OceanDrive/Rendering/Shaders/OceanDrive.metal). |
| BSDF, area lights and path continuation | [BSDF sampling and PDFs](../Sources/Asciine/Rendering/PathTracing/Shaders/PathTraceBSDF.h) serve the [integrator](../Sources/Asciine/Rendering/PathTracing/Shaders/PathTrace.metal) and [MIS estimators](../Sources/Asciine/Rendering/PathTracing/Shaders/PathTraceAreaLights.h). [TraceAreaLights](../Sources/Asciine/Rendering/PathTracing/TraceAreaLights.swift) builds the emitter distribution. |
| Temporal and spatial reuse | [Reprojection and validation](../Sources/Asciine/Rendering/PathTracing/Shaders/PathTraceTemporal.h) feed [spatial filtering and glyph hysteresis](../Sources/Asciine/Rendering/PathTracing/Shaders/PathTraceResolve.h). [PathTracer](../Sources/Asciine/Rendering/PathTracing/PathTracer.swift) specializes and binds both stages. |
| Exposure, HDR and ASCII composition | [Trace resolve](../Sources/Asciine/Rendering/PathTracing/Shaders/PathTraceResolve.h) maps exposed radiance to glyphs and packed colors. [TraceUniforms](../Sources/Asciine/Rendering/PathTracing/TraceUniforms.swift) defines the resolve packet. [ASCIIPresenter](../Sources/Asciine/ASCII/ASCIIPresenter.swift) binds the grid and atlas to the [final compositor](../Sources/Asciine/ASCII/ASCII.metal). |

## GPU grid contract

Each draw writes four floating-point attributes and an unsigned tag under depth testing. Tag zero marks uncovered background. Each scene interprets its own attribute values. The resolve pass writes cell and glow-seed textures at slots 0 and 1 and reads attributes, tags and depth at slots 2 through 4. `MetalRasterizer.encode` owns those common bindings and calls the scene's `bindResolve` for its additional inputs.

## Experimental HDR/EDR presentation

HDR is a per-view output capability, independent of scene and backend. The host
queries the destination display in the frame path only when HDR is requested.
Potential headroom above one permits EDR even when current headroom is still one.
The diagnostics panel can also query capabilities while SDR is active. Current
headroom is telemetry, not a tone-mapping input. `AsciineView` owns the extended-sRGB,
RGBA16Float IOSurface and layer EDR request; it falls back to SDR on an incapable
display. See [display capability](../Sources/Asciine/Host/EDRScreen.swift) and
[presentation state](../Sources/Asciine/Rendering/HDRPresentation.swift).

`SceneRenderer.selectHDRPresentation` prepares replacement presentation pipelines
before committing the new effective state. Failure retains the old state and
matching surface format for retry. Changing formats recreates grid/backend
resources and tracing history; changing intensity leaves transport history
intact. `ASCIIPresenter` replaces classic and scalar pipelines atomically. Scenes
continue to own materials, exposure, lighting, glyph policy, and SDR output
transforms; HDR adds no material classification or scene-specific calibration.

### Color domains and stage order

| Stage | SDR | HDR |
| --- | --- | --- |
| CPU/Metal raster resolve | Scene-authored RGB and glyphs; RGB is display-referred unless the scene opts into linear-light composition | Same resolve and glyph policy; retain extended RGB |
| Trace transport, history, filtering | Unexposed linear radiance | Identical transport domain; no display headroom in transport |
| Trace resolve | Apply exposure and the scene's SDR output transform; derive glyph appearance | Use the same SDR mapping for the default intensity ramp; store `clamp(D, 0, 1) + gain * max(D - 0.75, 0)` as the payload |
| Grid upload/storage | RGBA8Unorm cells and blurred glow | RGBA16Float cells and blurred glow; CPU upload uses four Float16 components, eight bytes per cell |
| ASCII composition | Blend atlas coverage, backing, backdrop and glow in the scene's authored domain; clamp at SDR output | Preserve the same composition domain; permit extended values on the float surface |

`D` is the exposed, scene-mapped RGB, not raw radiance. The trace extension knee
is fixed output policy. Raster RGB already supplies the available extension:
composition scales only its portion above one, before atlas blending. Gain one
preserves that payload; gain zero clamps cell RGB before blending, matching SDR
storage. Positive raster gains have no effect on values at or below one. Trace
payloads are already scaled at resolve and are not scaled again by composition.
The two backends therefore share an intensity control but retain different
experimental highlight sources; this is not radiometric calibration.

The highlight glyph mode uses the mapped cell color, so HDR extension can affect its thresholds.

Glow is seeded before final storage clamping and blurred at cell resolution.
Trace HDR retains the raw SDR-mapped glow seed, including on uncovered scattering
cells; glyphs on those cells also use the SDR appearance. Zero-gain HDR clamps
blurred glow at the SDR storage boundary and clamps the final composite. CPU HUD
writes happen after blur and update both byte and half-float cell representations,
so text does not seed new glow. CPU byte packing remains available for text and
diagnostic consumers; HDR arrays are allocated only when used.

Cell alpha always carries the atlas byte divided by 255, including the explicit
font flag. It is not opacity: the atlas supplies pixel coverage. Tags, cell RGB,
and glow use cell coordinates; final composites use output pixels. To associate
a composite sample with a tag, subtract the grid's pixel origin from the output
pixel center, divide by cell width/height, floor, then bounds-check against the
grid. Pixels outside the grid have no material class.

For `linearLight` scenes, decode authored backdrop/backing before blending and
encode the result with sRGB; HDR uses an unsaturated sRGB transfer function.
Display-space scenes keep display-space blending and write extended sRGB codes
directly. HDR never forces a scene into linear-light composition. Half-float and
8-bit storage have different quantization throughout packing, glow and composition.
Zero gain preserves the SDR mapping but does not guarantee the release visual
tolerance of one code step at every pixel, especially for linear-light tracing.
Keep release tolerances unchanged and measure HDR comparisons separately. Display capability and headroom telemetry stay in the host.
Ocean Drive's separate trace overlay still uses SDR packing. Float payloads do
not create extra raster highlights where the scene supplies none.

## Simulation time

The host advances live state before the adapters draw it. Stateful live scenes cap elapsed time at six ticks per callback before applying the standalone playback rate. Independent Spheres scales the full elapsed time. Shared Spheres evaluates its scheduled tick directly. Offscreen capture advances the scene explicitly. Reef and independent Spheres restart their Float clocks after six hours to limit precision loss.

Ocean Drive and Aquarium use `SceneClock` for local, fixed, and accelerated civil time. See the [Ocean Drive time model](scenes/ocean-drive.md#time-of-day) and [Aquarium time model](scenes/aquarium.md#time-of-day-and-backdrop) for their stepping policies and environment response.

## Settings lifetime

Each saver activation snapshots its settings when animation starts and uses that snapshot for rendering and scene construction until the activation ends. The active saver does not poll the settings file; changes take effect on the next activation. The standalone development host refreshes the snapshot and recreates its scene after a settings control change or an explicit restart. Settings previews refresh live.

The standalone window's Playback section applies a session-only renderer override, pause, and speed to the independent preview across scene changes. The Saved renderer choice restores the requested settings and the usual capability fallback. The standalone Time of Day Override follows Aquarium and Ocean Drive across scene switches. Saved restores the global preference. The override also offers cycle speed and civil-time freeze. Freezing civil time lets the running simulation continue. Each scene adds its own [Aquarium](scenes/aquarium.md#standalone-diagnostics) or [Ocean Drive](scenes/ocean-drive.md#weather-sky-and-atmosphere) diagnostics. The standalone controls require a host and saver bundle from matching builds.

The standalone window manages sidebar visibility and refresh through its sections. The saver view keeps diagnostic overrides for the session and forwards the existing Objective-C payloads to the scene diagnostics code. Scene-owned code validates and applies changes and supplies defaults and summaries. Aquarium requests tracer replacement when exposure, scattering, or water optics change. The renderer performs the replacement and manages the history and GPU resources.

**Fly Camera** starts at the selected scene's current view in the ordinary independent standalone preview. Enable it, then click the viewport to capture the mouse. Mouse look changes yaw and pitch; WASD moves relative to the view, Q/E moves down/up in world space, and Shift moves faster. Movement continues while simulation playback is paused. Esc or focus loss releases input and keeps the framing. Click the viewport to capture again. **Reset Camera** restores the scene's authored camera behavior, including Aquarium's current scripted drift.

The editor pose is session-only. It survives same-scene restarts, resizes and renderer switches; selecting another scene clears it. **Copy Camera Pose** copies a paste-ready instruction naming the scene and its final absolute world-space position, forward and up vectors, with round-trip Float precision. It does not change authored defaults or saved settings. Lens editing and shared display layout camera editing are not supported.

The standalone host owns capture and input. `DevelopmentSceneDiagnostics` owns the common fly controller and export format. Scenes opt into `DevelopmentCameraScene` and apply the pose to their authored lens. The same rasterization path handles authored, animated and fly-camera views. The tracer uses its existing camera reprojection and cut handling.

**Trace Samples** selects 1, 2, 4, 8 or 16 fresh samples per cell without changing saved preferences. It applies only to path tracing; rasterization reports the request as inactive. The sidebar and trace HUD show effective spp and temporal mode. Requested bounded history resolves explicitly to off at 8/16 spp, with the reason displayed. Returning to 1/2/4 restores bounded history. A changed effective configuration waits for pending GPU work and recreates only the tracer/history, preserving the scene and camera. Re-selecting the same configuration preserves history. **Reset Playback** restores the four-spp preset.

## Raster geometry

Scenes supply an effective camera and raster range. Aquarium and Spheres use forward depth `[0.05, 64)`. Ocean Drive uses a near plane at 0.05 with an open far range. Shared rendering owns camera-space projection, plane intersections and depth encoding. Ocean Drive retains its indexed geometry preparation, cached static projection and independent relighting. CPU polygon clipping includes the generated far boundary while the submitted depth range is half-open. The Metal detail segment clip uses an exclusive far test.

The CPU interpolates negative reciprocal depth for perspective views and linear forward depth for orthographic views. Smaller encoded values win depth tests. Metal triangle surfaces use homogeneous clipping and reversed floating-point depth. Aquarium and Spheres let the rasterizer write surface depth. Ocean Drive writes the interpolated attachment value from its fragment shader because that improved its measured total throughput. The near plane maps to the larger depth value, and zero is the clear value. An infinite perspective far plane uses `near / z`. Capture, parity and resolve decode the stored value to forward depth using the projection from that frame. Distance along a normalized world-space ray is forward depth divided by the ray's forward cosine. Cell rays sample half-integer grid centers. Perspective ray positions scale the camera-plane displacement by forward depth. Orthographic rays shift the origin by the displacement and follow the forward axis. See [CPU depth encoding](../Sources/Asciine/Rendering/RasterDepth.swift) and [Metal depth mapping](../Sources/Asciine/Rendering/Shaders/RasterDepth.h).

Depth interpolation is independent of material interpolation. Aquarium and Spheres preserve screen-affine surface attributes, including at generated clip vertices. Ocean Drive uses perspective-correct smooth attributes. Detail segment endpoints carry world-edge attributes through clipping. Aquarium's details select their own ASCII-cell samples and emit explicit depth in the surface attachment's units. Their bias applies to view depth after geometric clipping. Aquarium reserves part of the attachment range for biased samples closer than the geometric near plane. Edge detection still compares nearby depths in view units.

Ocean Drive's CPU rasterizer submits `attribute / z` for smooth attributes and divides the interpolated result by `1 / z` in resolve. Its Metal raster path declares perspective interpolation on `StreetVaryings` and receives the corrected attributes from the rasterizer. See [CPU submission and resolve](../Sources/Asciine/OceanDrive/Rendering/OceanDriveCPU.swift) and [Metal varyings](../Sources/Asciine/OceanDrive/Rendering/Shaders/OceanDrive.metal).

## Select and capture a scene

Aquarium is the default. For local interactive development, run `make run` to open the standalone development app with isolated development settings and live controls. For the installed screensaver, open **Options** from [Screen Saver settings](development.md#run-the-screensaver-or-standalone-host) or use the configuration CLI (pass `--env development` to target the development app's settings).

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

![Spheres on the GPU at simulation tick 435](media/spheres.png)

### Experimental image reference preview

The offscreen `image-reference` command evaluates PNG/JPEG photographs, concept
art and external renders through the production ASCII presenter. It requires
Metal, but creates no scene, camera, geometry or rendering backend.

```sh
make build/asciine-render
build/asciine-render image-reference reference.jpg --out build/reference.png
build/asciine-render image-reference reference.png --size 960x600 --scale 1 \
  --cell-scale 0.5 --glyph-style classic --resize-filter box \
  --out build/reference-box.png --comparison build/reference-comparison.png
```

`--size` is in points, `--scale` sets backing resolution, and the default is the
oriented source size at scale one. All four `--cell-scale` presets and all five
`--glyph-style` choices use the production grid and atlas. The image fits inside
the output without stretching or cropping; unused space is black. Comparison
columns are **source | nearest | box | lanczos**, each at the output size. PNG
paths must differ from the input and each other. Parent directories must already
exist.

The conversion pipeline first resizes the image into a linear Float32 RGB buffer
with exactly one pixel per character cell, then selects a glyph for each pixel. The buffer already represents rectangular cell footprints,
aspect fit and the production grid's padded origin; it is indexed directly with
no second resize or aspect-fit. There is no intermediate PNG quantization.

Choose `--resize-filter nearest|box|lanczos` (default: `nearest`). Nearest reads
the source pixel at each cell center. Box integrates source-pixel overlap over
the complete cell footprint in linear light, retaining black contributions outside the image.
Lanczos is separable Lanczos3, widened by the source-pixel footprint when reducing
resolution, with unit-width reconstruction when enlarging. Its kernel is normalized
over its full support with black beyond the source; ringing and overshoot are
retained until glyph selection and SDR presentation apply their existing clamps.

```sh
build/asciine-render image-reference reference.jpg --resize-filter lanczos --out build/reference.png
```

ImageIO applies EXIF orientation. CoreGraphics converts the decoded image's color
profile into linear sRGB; transparency is composited over black in linear light.
All filters use the same image framing and cell footprints. The comparison's
source column uses the same oriented, color-converted, opaque image, scaled
continuously for display.

The tooling policy selects a Classic atlas index by nearest measured ink to the
square root of relative linear luminance (Rec. 709 coefficients). Scalar styles
reuse the presenter's existing ink-based remapping of those indices. Glyph ink
retains sampled RGB; luminance does not replace hue. Half-float cell textures
carry linear RGB and the normalized atlas byte; the production presenter blends
atlas coverage over black in linear light and encodes the final SDR sRGB PNG.
Out-of-sRGB colors clip at SDR output. This does not preserve HDR image metadata,
extended output range, or the source's full average brightness through sparse
font coverage.

The command reuses `GridMetrics`, `CellFont` through `ASCIIPresenter`,
`GlyphMasks.nearest`, the supported atlas styles, ASCII composition, offscreen
readback and PNG export. The tool reads the presenter's 96-slot Classic atlas
and follows the existing `ASCIIGridTextures` alpha-byte contract. Its small
atlas-ink measurement mirrors the presenter's private style-remapping mechanism;
no shared interface was expanded for this experiment.

Ordinary images provide no depth, normals, ownership, material identity,
illumination separate from reflectance, emission, or temporal correspondence.
The tool supplies no geometric coverage or inferred glow. Native scene glyph
policies and backdrops therefore remain distinct from this reference policy.
Results can guide composition, palette and feature size, but cannot predict a
native scene's lighting, simulation or material-dependent glyphs.

Run `make check-image-reference` for synthetic gradients, boundaries, thin lines,
saturated colors, transfer functions, transparency, EXIF rotation, aspect fit,
filter determinism, standalone/comparison pixel agreement, Lanczos filtering, CLI
validation, and all density/style combinations. To retain generated fixtures
and comparison PNGs under the ignored build directory:

```sh
ASCIINE_REFERENCE_ARTIFACTS="$PWD/build/image-reference/fixtures" make check-image-reference
```

Input is limited to 40 million pixels; scaled output to 16 million pixels,
16–16384 pixels per side, and scale to `(0, 4]`. Determinism is checked for decoded
output pixels on the same machine and font/toolchain, not PNG metadata or font
rasterization across OS releases.

### Record an offscreen clip

`--video START,DURATION,FPS` advances the simulation to the start time in seconds, then streams raw BGRA frames. Pipe those frames into FFmpeg to encode a clip. Match FFmpeg's input size to the render size multiplied by the backing scale, and match its input frame rate to the capture rate.

```sh
set -o pipefail
build/asciine-render --scene spheres --backend gpu --technique path-tracing \
  --size 1280x720 --scale 1 --cell-scale 1 --glyph-style classic --seed 7 --no-hud --video 3,8,30 |
  ffmpeg -f rawvideo -pixel_format bgra -video_size 1280x720 -framerate 30 -i pipe:0 \
    -c:v libx264 -preset slow -crf 19 -pix_fmt yuv420p -movflags +faststart build/spheres.mp4
```

For a lossless preview of the same capture, save a raw frame as PNG before video encoding. FFmpeg is only needed for encoding recordings.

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

In Options, select **GPU** and **Path tracing** for Aquarium, Spheres, or Ocean Drive.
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

### Offscreen ray tracing modes

The `raytrace` subcommand uses `--mode` to select a raster backend, a diagnostic pass, or path tracing.

| Mode | What it shows |
| --- | --- |
| `cpu`, `raster` | CPU or Metal rasterization for comparison with a ray-traced frame. |
| `visibility` | Primary hits and unshadowed diagnostic shading. Use it to inspect geometry, ownership, normals, and depth. This is the subcommand default. |
| `shadows` | The same primary hit with directional shadow rays. Use the blocker output to inspect light visibility. |
| `mirror` | Diagnostic shadowing plus one ideal reflection on reflective surfaces. Use the reflection output to identify what the secondary ray hits. |
| `path-tracing` | The full light-transport estimator, with configurable sampling, bounces, denoising, and accumulation. |

The firefly filter runs within spatial denoising. With `--denoise off`, the CLI reports the requested filter and marks it inactive. Update older commands to use the descriptive mode names above. Capture manifests retain the exact invocation, so older captures and benchmark results can still be read. Temporal comparisons select each renderer's advertised path-tracing spelling, including the spelling required by an older baseline executable. See the [temporal provenance workflow](temporal-accumulation.md#capture-and-compare).

### Capture Spheres material overrides

```sh
build/asciine-render raytrace --scene spheres --mode path-tracing --freeze \
  --samples 4 --bounces 2 --trace-seed 7 --denoise off \
  --spheres-materials '[{"surface":"ground","mode":"diffuse-ggx","pigment":[0.4,0.45,0.5],"roughness":0.2,"f0":[0.07,0.12,0.2]}]' \
  --diagnostics build/spheres-materials --out build/spheres-materials.png
```

The option accepts a nonempty JSON array for offscreen Spheres path-traced captures with `--diagnostics`. Use each surface ID at most once (`ground`, `coral`, `blue`, `gold`). Omitted surfaces keep their authored materials. Every override includes a three-channel linear RGB `pigment`. Use `diffuse` by itself, `mirror` with `probability`, or `ggx` or `diffuse-ggx` with `roughness` and three-channel linear RGB `f0`. All material numbers range from zero to one.

Both Spheres override options reject duplicate JSON object keys and trailing commas.

The editable tracer requires MIS (`--mis on`, the default). The CLI accepts `--bounces 1...8`. Use a fresh diagnostics directory for each capture. When the GPU accepts the edit, the diagnostic `capture.json` records the revision and resolved surfaces in slot order under `spheresMaterials`. GGX surfaces include both input roughness and effective alpha. Zero roughness makes the GGX lobe a delta, and positive roughness below 0.01 shares the same effective floor. Positive input that rounds to zero is rejected. Ordinary captures omit this section.

### Edit Spheres lighting

Open the standalone development sidebar, select **Metal Path Trace** in
**Playback**, and use **Lighting** to choose the primary directional light,
secondary directional light, or environment. The secondary light starts
disabled. Both directional lights point from the surface toward the light.
Azimuth runs from +Z toward +X through 0–360°, with 0° and 360° equivalent.
Elevation runs from −90° (down) to +90° (up). Both sliders use 0.5° increments
for edits. The authored direction retains its full precision until edited.

The color wells edit sRGB colors. The editor converts the RGB channels to
linear light before multiplying them by intensity. Intensity spans 0–16× in
0.05× increments. Environment intensity scales both ends of the gradient.
Disabling a source supplies zero radiance to both direct and reflected
transport where that source contributes. Its editor values remain available
when it is enabled again. **Reset Lighting** restores the exact authored
lighting and the default editor values.

Edits stay in the standalone Spheres session. A completed path-traced frame
updates the inspector's applied status. Multiple edits before rendering use
the latest values. Changes to effective lighting clear transport and glyph
history through the trace input's reset callback. Editing an inactive source
retains history while its radiance is zero.

#### Capture Spheres lighting overrides

Pass a nonempty JSON object with any of `primary`, `secondary`, and
`environment` to `--spheres-lighting` in an offscreen Spheres
`--mode path-tracing` capture with `--diagnostics`. The directional fields are
`enabled`, `azimuth`, `elevation`, `color`, and `intensity`. The environment
fields are `enabled`, `skyLow`, `skyHigh`, and `intensity`. Enabled values are
JSON booleans. Colors are three sRGB channels in [0, 1], and angles and
intensity use the inspector's ranges without slider rounding. Omitted fields
keep their authored values.

```sh
build/asciine-render raytrace --scene spheres --mode path-tracing --freeze \
  --samples 4 --bounces 2 --trace-seed 7 --denoise off \
  --spheres-lighting '{"primary":{"azimuth":45,"elevation":55,"color":[1,0.8,0.6],"intensity":2},"environment":{"enabled":false}}' \
  --spheres-materials '[{"surface":"ground","mode":"diffuse","pigment":[0.4,0.45,0.5]}]' \
  --diagnostics build/spheres-lighting --out build/spheres-lighting.png
```

Use a fresh diagnostics directory. With lighting overrides, version 1 of
`capture.json` includes `spheresLighting` with both normalized directions and
the effective linear RGB values of the directional lights and gradient.
Zero RGB marks a source with no radiance. Without the option, the manifest
omits `spheresLighting`.

### Time of Day

**Time of Day** in Options applies to Aquarium and Ocean Drive. It defaults
to system time. Fixed time accepts any hour and minute. The day/night
cycle starts at midnight and runs through a day in 120 seconds at the
default cycle speed. The preference stays selected when switching scenes.
Spheres hides the control.

Settings use system time until a valid global `timeOfDay` is saved. The
former `oceanTime` and `aquariumTime` preferences are ignored.

```sh
Tools/asciine config set --time-of-day 18:30
```

Regular capture and raytrace commands default to system time. Specify a fixed
time or cycle for repeatable results. Aquarium and Ocean Drive snapshot
fixtures default to 12:00 and 00:00 respectively. Each scene supplies one
civil-time sample to its renderers. At a fixed time, fish, water, weather,
and traffic keep advancing.

### Optical transport and presentation

A trace adapter can supply a homogeneous medium below a planar boundary.
The tracer applies Beer–Lambert attenuation to the submerged part of each
segment. Directional and environment light use the adapter's finite optical
distance while visibility retains the normal ray range. Bounded history
stores surface radiance before camera-path attenuation and applies the
current path after blending.

Closed dielectric meshes use Fresnel reflection and Snell refraction and
require outward-facing triangles and a common interior index. The camera
starts outside those volumes. Overlapping volumes form one clear region for
bulk attenuation. The flat medium boundary provides the exterior index and
optical distance without bending rays at the boundary itself. Explicit light
visibility treats dielectric geometry as blocking. A primary dielectric hit
uses current-frame radiance to avoid stale color behind a moving interface.
Thin diffuse transmission splits incident light between the two sides of a
surface without changing the path medium.

Optional isotropic single scattering integrates directional in-scattering
along the submerged primary segment up to the first hit or finite miss
distance, testing light visibility in six intervals. Extinction includes
absorption and scattering for all transport segments. Volume radiance stays
independent of surface and glyph history and can appear on misses without
generating coverage. A procedural presentation sky takes priority on misses.
Procedural sky glyphs require display-space composition. Diagnostic captures
record linear RGB and the visibility ray count in `volume-radiance.f32`.
Optional surface waves focus direct light
at a primary surface without changing geometry or the planar medium boundary.

Resolve applies exposure before output mapping and glyph selection. The gain
affects surface radiance and in-scattering. Transport, temporal history and
spatial filtering retain unexposed floating-point HDR radiance.
`TraceScene.outputTransform` optionally selects the shared path tracing output mapping;
absent selection preserves legacy behavior:

- **Legacy** divides exposed RGB by `1 + compression × (1 + peak)`. At zero
  compression it is unbounded. At positive compression its peak approaches
  `1 / compression`, which can exceed one and clip channels independently at glyph storage.
- **Bounded peak** divides exposed linear RGB by `1 + max(R, G, B)`. This
  smooth shoulder preserves chromaticity and bounds finite nonnegative colors
  to `[0, 1]` before packing. Exposure remains active; legacy tone compression
  does not apply. It requires linear-light ASCII composition.

The mapped surface determines relative illumination and glyph selection. Final
glyph color and glow seeds map the original exposed surface plus in-scattering
once; volume-only misses use the same mapping. Switching the selection clears
only glyph stabilization, retaining physical radiance history and acceleration
structures. The callback is sampled once per frame. Earlier tracing stages
retain legacy output.

In SDR, resolved glyph and blurred glow textures use RGBA8. Bounded mapping
prevents channel clipping at their inputs; later backdrop/glow additions can
still exceed one before the final SDR storage clamp. Experimental HDR instead
uses the half-float presentation path described above. Compositing remains in
linear light only for scenes that opt in.

Capture the orange/white fixture or the fixed-noon Aquarium suite in a new output directory:

```sh
build/asciine-render raytrace color-audit build/color-fixture --output-transform bounded-peak
build/asciine-render raytrace color-audit aquarium build/color-aquarium
```

Without the flag the orange/white fixture uses legacy output. The independent fixture checks
neutral-light HDR radiance and predicted glyph storage against GPU readback.
Legacy runs also generate color-only replays retaining glyph IDs with glow
disabled; bounded runs exercise actual glyph selection, glow and composition.
Aquarium captures include material tables, linear radiance planes, final pixels,
camera/light/medium metadata and frozen-history controls. Changing camera depth
also changes perspective framing, so match surface samples before attributing
differences to optical distance alone. path tracing captures accept `--camera-z-offset -3...8`.

For glyphs representing additive radiance on empty cells, a composite style can
opt into additive uncovered-glyph presentation. It requires an explicit surface
coverage mask; covered cells and missing-mask calls retain ordinary blending.
The compositor restores the backdrop displaced by glyph alpha while retaining
the existing glow weighting, then performs the usual display encoding. This is
for radiance-only glyphs, not opaque sky or HUD colors. It does not model
transmittance of the independent backdrop. The default is ordinary blending.

### Static area lights

The scene supplies placed geometry, material semantics, and lighting schedules. Its path tracing adapter converts those materials, applies the schedule to emission, and marks meshes for explicit light sampling with `TraceMesh.samplesEmission`. Each marked mesh requires one static instance with a positive-determinant transform. The shared tracer validates the instance and builds the area-light distribution from the emissive faces, weighted by emitting area and luminance in the default mode.

`TraceEmission.angular` optionally modulates emitted radiance with a normalized directional lobe; absent profiles remain Lambertian. A mesh-local preferred tangent and the actual geometric normal define the emission frame. Explicit samples cache the world tangent; surface hits use the current instance transform. All emission paths use the same angular evaluation. The projected hemisphere integral remains pi, so fixed area and base radiance preserve total emitted power without changing the global light CDF, area-to-solid-angle PDF or MIS. Directional profiles currently require one-sided, non-deforming, positive-determinant geometry and a nondegenerate tangent on each emitting face. Invalid parameters or frames are rejected during preparation/update.

An appearance update can change which faces emit and refresh the light distribution without rebuilding geometry. Emissive faces on unregistered meshes can still contribute when a path hits them. Run `make check-raytrace` to verify the area-light fixtures.

An optional revisioned pigment source updates diffuse reflectance without
changing material indices, topology, emission, reflection, transmission, or
glyph semantics. Updates must supply the existing material count with finite
RGB values in `[0, 1]`; changed entries must be non-emissive diffuse materials.
The tracer replaces the material buffer and clears transport and glyph history,
since secondary illumination can change globally. Tracers without either material update source retain their fixed material buffers and history behavior.

### Runtime material updates

A scene can opt in to a revisioned snapshot of pigment and opaque reflection
overrides. The scene owns editable identities, slot assignments, and the
immutable authored table. The runtime source supplies the latest complete
override map at the frame boundary. An omitted entry restores that slot's
authored values. Multiple edits before a frame coalesce into one snapshot.

Only opaque, non-emissive diffuse, legacy mirror/diffuse, isotropic GGX, and diffuse + GGX
slots can participate. Material assignment, glyph policy, sidedness, emission,
thin transmission, dielectric and variable gloss fields remain construction-time
properties for this contract. The Aquarium pigment-only source retains its
existing rules. Each tracer accepts one material update source.

TraceAcceleration validates and packs the entire candidate before replacing
the material buffer. A rejected revision leaves the previous table active.
Metal command buffers retain their bound table through completion. Trace,
temporal, and glyph resolve bind the same replacement table for the frame.
If the packed fields match, the revision is accepted without an upload or
history reset. This includes distinct positive roughness values that share
the GGX floor.

The tracer resets bounded temporal radiance, progressive radiance, and glyph
history on an effective edit. The reset applies to the complete frame because
secondary rays can carry changed radiance to other objects. The other ordinary
frame conditions for updating acceleration structures continue to apply.

Spheres' standalone source opts into the existing GGX-capable transport
pipeline at tracer construction. Transitions between supported models only
replace the table. The regular path-tracing and screensaver specialization
still derives GGX capability from the authored materials. See the [trace
inputs](../Sources/Asciine/Rendering/PathTracing/TraceScene.swift),
[material upload](../Sources/Asciine/Rendering/PathTracing/TraceAcceleration.swift),
and [tracer](../Sources/Asciine/Rendering/PathTracing/PathTracer.swift).

### Isotropic GGX

A trace adapter can use `TraceReflection.ggx(roughness:f0:)` for an opaque,
non-emissive surface. Perceptual roughness and linear RGB F0 are finite in
`[0, 1]`. Positive roughness maps to `alpha = max(roughness, 0.01)^2`.
The floor regularizes the narrowest finite response. Zero roughness reflects
about the shading normal with a deterministic RGB Schlick weight. The delta
has no finite directional density.

The finite lobe uses isotropic GGX, height-correlated Smith masking and
shadowing, componentwise Schlick Fresnel, and Heitz visible-normal sampling.
Both world-space directions must lie above the oriented shading and geometric
normals. A clipped direction contributes zero to its original sample attempt.
The Float32 finite-pair support also requires
`alpha * length(view + toward) >= 64 * Float.ulpOfOne * (1 - alpha^2)`.
Near opposition, reconstructing the half-vector magnifies the rounding of the
world ray direction. The bound excludes unresolved narrow-lobe connections
symmetrically in sampling and evaluation. Rejected draws keep their original
sample denominator. The bound is zero at maximum roughness and does not
apply to delta reflection.
Transport models one microfacet reflection per surface interaction, so even
unit F0 can lose energy at positive roughness. Shading-normal clipping can
reduce reflectance further. Pigment still supplies the glyph illumination
reference independently of F0.

Triangle emitters use the prepared CDF's quantized selection mass and balance
MIS where light and BSDF proposals overlap. GGX forms a receiver-relative
offset to the sampled planar point. The first intersection must identify the
selected triangle and reconstruct a point consistent with the ray from its
barycentric coordinates. Both proposals use Metal's reported intersection
distance for the PDF and near cutoff. The continuation-shaped query decides
whether the BSDF strategy can reach the endpoint within range. The terminal
estimator uses the full light-only weight. Ordinary directional and spot sources use projected GGX scatter
with a factor of π to match the existing Lambertian calibration. Spotlight
irradiance export retains its material-independent projected response.
Delta GGX receives its reflected light through a traced emitter hit or
environment escape. Environment disks and analytic sources remain additive
as authored by the scene.

GGX transport requires MIS and a positive bounce budget. It is incompatible
with focused surface-wave lighting or closed dielectric materials in the same
tracer. A GGX slot cannot emit, use thin transmission, or change through the
live diffuse pigment source. Visibility and shadow passes use diagnostic
pigment shading for a GGX slot, and mirror mode gives it zero legacy mirror
probability. No production adapter assigns GGX by default.

The shared 80-byte table keeps the legacy field offsets and appends F0 and
alpha at byte 64. The trace pipeline specializes once per tracer for GGX capability. Temporal and resolve use the same stride and their normal
material bindings. The four-sample preset and existing history and filtering
are shared with other materials. Reflected detail can move independently of the
receiver tracked by history, and spatial filtering can soften small highlights.

### Diffuse + GGX

`TraceReflection.diffuseGGX(roughness:f0:)` reuses the isotropic GGX lobe and
adds a reciprocal diffuse BRDF scaled by the linear RGB pigment. With
`A(c) = 1 - (1 - c/2)^5`, diffuse reflection is
`28/(23π) × pigment × (1 - F0) × A(cosOutgoing) × A(cosIncoming)`.
The diffuse and single-scattering specular terms share a conservative
per-channel energy bound. The
[shader](../Sources/Asciine/Rendering/PathTracing/Shaders/PathTraceDiffuseGGX.h)
documents the bound and uses its two terms to choose between cosine-weighted
diffuse sampling and GGX VNDF sampling.

Finite samples use the sum of both BRDF terms and the probability-weighted sum
of their solid-angle PDFs. Area-light sampling and emitter-hit MIS use that same
finite PDF. Unresolved GGX half-vectors leave diffuse evaluation available.
Rejected proposals count as zero-valued attempts. At zero roughness, the GGX
proposal is a delta weighted by inverse selection probability. The finite
diffuse term remains available to analytic and area lights, while delta emitter
hits keep full weight. The mixed mode uses the same eligibility rules and
80-byte record as pure GGX.

## Scene references

- [Aquarium](scenes/aquarium.md) covers Reef geometry, underwater lighting, and the standalone diagnostics workflow.
- [Ocean Drive](scenes/ocean-drive.md) covers a headless traffic and weather model shared by the CPU and Metal adapters, plus Blender asset authoring and Asset Preview.
- [Testing](testing.md#visual-and-throughput-verification) lists parity, snapshot, and host checks for the supported scenes.
