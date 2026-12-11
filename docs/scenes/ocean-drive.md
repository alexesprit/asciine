# Ocean Drive

## Capture and compare

Ocean Drive is a fixed perspective view of four fictional hotels across a coastal road. Choose **Ocean Drive** in Options or use the configuration CLI. The two capture commands use seed 7 and frame the same buildings at different aspect ratios and densities.

```sh
Tools/asciine config set --scene ocean-drive --backend gpu --display-mode independent
make build/asciine-render
build/asciine-render --scene ocean-drive --backend gpu --seed 7 --size 960x600 --scale 2 --times 0 --no-hud --out build/ocean-normal.png
build/asciine-render --scene ocean-drive --backend cpu --seed 7 --size 1280x720 --scale 2 --denser --times 0 --no-hud --out build/ocean-denser.png
build/asciine-render snapshot capture build/ocean-snapshots local --scene ocean-drive
build/asciine-render --scene ocean-drive --backend gpu --technique path-tracing \
  --rain-mode on --time-of-day 00:00 --times 7.25 --out build/ocean-trace.png
make check-ocean-drive
```

Palms bend in a light breeze. Repeating a capture with the same seed and simulation time reproduces the same pose. The parity check exercises fixed-seed mesh generation, near clipping, road depth, visible materials and per-cell CPU/GPU agreement.

### Curb lamps

The two palm rows line up across the road at 9 m intervals. Nine curb lamps alternate sides midway between adjacent palms in the indexed street mesh used by CPU rasterization, Metal rasterization, and path tracing. Each row has 18 m between lamps and is offset by 9 m from the opposite row. Placement yaw rotates the complete fixture about its base, so both supports and heads extend inward over the road; head tilt remains independent. The lenses face the road. Edit [StreetLamp.blend](../../Sources/Asciine/OceanDrive/Assets/Sources/Street/StreetLamp.blend) and use the asset export workflow below to update the fixture.

The curb lamps are on from 18:00 to 06:00 on the Ocean Drive clock and whenever filtered atmospheric gloom reaches 0.55. Otherwise the fixtures stay visible with unlit lenses. Path tracing also samples the lenses for illumination and reflections. Preview the production layout at midnight with this command. Change `--time-of-day` to `12:00` to check the daytime appearance.

```sh
build/asciine-render raytrace --scene ocean-drive --mode path-tracing --production-lighting \
  --window --time-of-day 00:00 --samples 4
```

Full-scene initialization requires valid packaged scenery meshes and, when traffic is enabled, vehicle meshes. A missing or invalid asset stops initialization with its path and validation error. The `raytrace --require-assets` option lists the assets loaded for a full-scene capture. `--production-lighting` also selects the production night sky fill and rain overlay for path tracing captures. The separate `--street-lamp` diagnostic isolates one fixture and follows the selected mode at any scene time. See `raytrace --help` for its controls.

Path-traced curb lamps use the power-normalized asymmetric profile (20° aim, exponent 2, transverse sharpness 10), spreading light along the road while reducing rearward spill. Other emitters remain Lambertian. For controlled path-tracing photometry comparisons, `--street-lamp-emission lambertian` preserves constant radiance. `--street-lamp-emission 20,2,10` selects aim (degrees relative to the lens normal, toward its local overhang), cosine exponent and transverse sharpness. This example spreads farther along the road than across it. Supported ranges are absolute aim below 80°, exponent 1–32 and sharpness 0–32. Power normalization preserves intensity and emitter area; the option changes neither placement nor light selection. It applies to production fixtures or the isolated `--street-lamp` diagnostic. Raster adapters retain their stylized illumination and reject directional-profile requests.

## Edit Ocean Drive models in Blender

Open a `.blend` file in [Ocean Drive's asset sources](../../Sources/Asciine/OceanDrive/Assets/Sources). Edit the mesh and save the source. The exporter reads triangles, quads, n-gons, evaluated modifiers and split normals. Use Blender 5.3.0 for byte-identical exports.

Keep the Blender custom properties that identify the asset and its materials.

- Set `asciine_kind` on the mesh object to `street`, `vehicle` or `palm`. Vehicles also need `asciine_front`, `asciine_rear` and `asciine_wheelbase`.
- Set `asciine_finish` on each material. Constant Principled BSDF Base Color supplies the pigment unless `asciine_body_paint` selects the vehicle paint. Use `asciine_role` for scene-specific material roles and `asciine_lamp` for lamp groups. The [exporter](../../Tools/blender/ocean_drive/exporter.py) lists the lamp group names.
- In `Skyline.blend`, give each tower body a `tower-N` role, with tower IDs from 0 to 7. Give each window a `window-N` role and set its `asciine_window_tower` to the parent tower ID. The window number identifies a room within that tower.
- Set `asciine_hinge`, `asciine_crown` and `asciine_upper_trunk` on the palm object. Assign `asciine_part` to moving-part materials. Frond materials also need `asciine_frond_axis` in Blender local coordinates and `asciine_frond_phase` in radians.
- Set `asciine_flat_samples` on the mesh object to use polygon-wide lighting samples on flat faces. Smooth faces and custom normals retain their evaluated corner normals.

The export command builds the runtime validator and replaces the generated file after validation.

```sh
make export-ocean-assets ASSET=Sources/Asciine/OceanDrive/Assets/Sources/Vehicles/Coupe.blend
make export-ocean-assets
make check-ocean-assets
```

The first command exports one asset. The second exports all Ocean Drive assets. The third checks that the generated bytes are current and runs the Blender compatibility and renderer checks. Run `make check-ocean-blender` to run the compatibility fixtures on their own. Set `BLENDER=/path/to/blender` for a different installation. Ordinary builds use the checked-in files under `Assets/Runtime`. Commit the edited `.blend` and generated `.json` together.

If the validator is already built, use `python3 -B -m Tools.blender.cli ocean-drive [SOURCE ...]`. Pass `--check` to compare bytes or `--output PATH` to export one explicit source to another destination.

Python tooling under `Tools/blender/` and `Tests/cli/` is checked with Ruff and Pyright using `uv` (`pyproject.toml` and `uv.lock`, targeting Python 3.11+ compatibility while running on Blender 5.3.0's embedded Python 3.13 runtime). Run `make lint`, `make format`, and `make typecheck` without requiring Blender installed; install or refresh the locked environment with `uv sync --frozen --group dev` (or `make bootstrap`).

### Audit an asset

With `build/asciine-render` built, run the read-only audit on a single Blender file.

```sh
Tools/asciine mesh-audit Sources/Asciine/OceanDrive/Assets/Sources/Vehicles/Hatchback.blend
```

The command exports to a temporary directory and runs the runtime validator. Review findings exit successfully. Invalid input, export or validation failures exit with an error. Face indices refer to the evaluated mesh, so modifiers can change their correspondence to Edit Mode.

The default report flags a flat shading normal more than 30° from an exported triangle and skips smooth or custom normals. For vehicles it also samples open mirror boundaries at corners and edge midpoints. It reports a mount when samples are both inside and outside one closed painted body with window glass. This check recognizes a painted housing with a material whose name contains both “mirror” and “glass”. Other naming conventions and openings between samples can escape detection.

Add `--inspect` to list thin triangles, component boundary counts and pairs of touching or intersecting components during a modeling session. These measurements are informational.

For automatic export, run `make build/asciine-render` once. Then run the following in Blender's Python Console, substituting the absolute path to your checkout.

```python
import sys
sys.path.insert(0, "/path/to/asciine")
from Tools.blender.export_on_save import enable
enable()
```

This applies to the current Blender session. Saving `Assets/Sources/Vehicles/Coupe.blend` writes `Assets/Runtime/Vehicles/Coupe.json`. The handler watches the registered source trees and keeps the previous JSON if export or validation fails. Keep the vehicle origin, bumper dimensions and wheel contact height aligned with the traffic contract. For a palm, assign each deforming triangle to one rig part and use the authored hinge and crown as its attachment points.

Open the exported file in Asset Preview once and leave it running while you edit in Blender.

```sh
build/asciine-render raytrace --scene ocean-drive --mode raster --window --time-of-day 12:00 \
  --asset Sources/Asciine/OceanDrive/Assets/Runtime/Vehicles/Coupe.json
```

Drag to orbit, scroll to zoom and press **R** to reset the camera. Press **1** for CPU, **2** for Metal raster, **3** for Metal path tracing, or **D** to switch density. Add `--rain-mode on` to inspect a vehicle over wet pavement, and use `--freeze` to hold the simulation time. The window loads new JSON after each successful export. A rejected update leaves the last valid model and camera available while the status line displays the error.

## Geometry and rendering

`OceanDriveGeometry` generates indexed triangles in metres with Y up. Hotels 10–13 face +Z along an X-axis street. The curb is at Z = 2.25 and the two lane centers are at Z = 4 and 7.5. Windows, fins, canopies and the sunrise marquee belong to their hotel. The seed controls window light, palms and the distant roofline. `OceanDriveLens` owns the eye position, direction, focal length and framing independently of this layout.

The CPU adapter caches clipped geometry and submits triangles through [perspective-correct interpolation](../../Sources/Asciine/OceanDrive/Rendering/OceanDriveRasterInterpolation.swift). [CPU cell resolve](../../Sources/Asciine/OceanDrive/Rendering/OceanDriveCPUResolve.swift) and [Metal cell resolve](../../Sources/Asciine/OceanDrive/Rendering/Shaders/OceanDrive.metal) own the subsequent road and atmosphere effects. The shared [spotlight descriptor](../../Sources/Asciine/Rendering/SpotLight.swift) carries placement and cone data to each renderer. The road beam uses decoded forward depth and an unnormalized, forward-scaled perspective ray. Sky sampling normalizes the ray and haze uses the distance along it.

The raster adapters use the shared perspective projection and a near plane at 0.05 metres. CPU rasterization interpolates negative reciprocal depth and uses clipped source-corner weights to reconstruct smooth shading. Metal clips in homogeneous coordinates and interpolates smooth attributes perspectively. Its fragment shader commits the reversed depth generated by the rasterizer. The resolves reconstruct forward distance for world-space lighting, reflections, haze and weather. Buildings retain their projected geometry as the lighting changes. Both adapters use the scene's face normals, pigments and finish tags and resolve through the standard glyph atlas, glow blur and compositor. Palm fronds use two-sided diffuse lighting and the trunk uses one-sided lighting. Each palm has an anchored lower trunk, a bending upper section and independently swaying fronds. The CPU poses and reprojects the moving faces. Metal retains the rest mesh, face normals and part parameters on the device. Its vertex shader applies the same world-space rotation or shear and inverse-transpose normal transform before lighting and projection. Palm animation uploads simulation time, wind strength and the horizontal weather wind vector each frame. The scene-local wind intensity scales motion, with zero restoring the rest pose. Neon, including vehicle lamps, and lit hotel windows seed Ocean Drive’s glow. A peak RGB channel above 0.70 starts a smooth bright-pass, so saturated signs retain their hue. The glow spreads two columns and one row around those sources. All scenes composite status and performance glyphs after the scene blur.

## Traffic

Ocean Drive uses open traffic in two right-hand lanes. The hotel-side lane at Z = 4 runs west and the outer lane at Z = 7.5 runs east. Cars enter nose-first at X = −90 or +88 and leave once their rear bumper clears the opposite boundary. The western endpoint sits behind the camera. The road stays flat through the promenade and slopes down east of X = 60 to hide the eastern endpoint. Each admission gets a new trip ID and a desired speed between 3.6 and 8.2 m/s. The fleet has 38 equally likely appearances. Coupes, wagons, five-door hatchbacks, and five-door liftbacks each have eight paint colors. SUVs come in sage, pearl, smoky plum, and sand. A low, wedge-shaped sports car in scarlet or pearl white accounts for about one in 19 trips.

`OceanDriveTraffic` advances at 60 fixed ticks per simulation second. It takes lane coordinates, per-lane arrival intervals, footprints, speed range, clearance, time headway, acceleration and comfort-braking limits and capacity from `TrafficSettings`. Each lane draws random gaps of 150–380 ticks at the regular daytime rate. The clock scales how fast each gap counts down. The countdown runs at one-third speed from 22:00 to 04:00 and reaches 1.5 times daytime speed at the 08:00 and 17:30 peaks, with gradual transitions. A blocked entrance holds one pending arrival until there is entry clearance and a free place among the lane’s eight positions. The scene runs 45 seconds of seeded traffic at the starting hour's rate before drawing the first frame.

Within each lane the simulation updates cars from front to back. A follower targets its leader's speed plus a correction for the difference between actual and desired bumper clearance. Desired clearance is 1.6 metres plus 1.1 seconds of travel at the follower's current speed. Normal braking is limited to 2.8 m/s². If that rate would leave too little clearance at the end of the tick, the follower brakes harder, just enough to preserve the required gap behind the leader’s updated rear bumper. Rear lamps brighten in proportion to measured deceleration. Headlamps follow the environment’s vehicle-light intensity. Braking modulates the rear lamps within that intensity.

The model uses the project’s seeded RNG and has no graphics or host dependencies. The two render adapters read the same published cars. Both use the scene's lane-to-world pose, trip owner and lamp intensity. Meshes and Metal buffers for all appearances are built once. Metal draws the static street and then the active cars with small per-draw constants. CPU projects visible cars from the same mesh library. Logical trip IDs are 64-bit; the diagnostic grid uses 16-bit owner tags. Multiple views could sample a single model at a shared tick. Ocean Drive currently uses independent scenes.

Ocean Drive uses Double elapsed seconds and integer weather and traffic ticks, so it can keep its running street across the six-hour boundary and viewport changes. Civil lighting samples local wall time independently on live resumption.

Run `make check-traffic` for the headless simulation suite. It uses the SwiftPM engine target and runs without a Metal device or display. The fixtures can supply explicit initial cars and close a lane to new arrivals. `swift test --filter OceanDriveGeometryTests` checks graded lamp anchors and entry and exit visibility. `make check-ocean-drive` checks render parity and brake-light behavior.

Use `ASCIINE_OCEAN_NO_TRAFFIC=1` when capturing a Phase 1 comparison. The seed still reproduces the same architecture and palms. At Normal density, nearer vehicles show separate wheels and lamps while distant vehicles resolve to a few cells. The CPU refreshes its projection cache when the effective camera changes. Fine roof and window details read best at Denser density.

## Time of day

Ocean Drive follows Asciine’s global **Time of Day** preference. It defaults to system time and also supports a fixed hour and minute or a two-minute day/night cycle. Offscreen rendering defaults to system time. Snapshot fixtures use midnight for repeatability.

```sh
Tools/asciine config set --time-of-day local
Tools/asciine config set --time-of-day 18:30
build/asciine-render --scene ocean-drive --time-of-day 06:00 --times 4 --no-hud --out build/dawn.png
build/asciine-render --scene ocean-drive --time-of-day cycle --times 0,30,60,90 --no-hud --out build/cycle.png
```

Ocean Drive uses `SceneClock` to read the current calendar and time zone when local mode is selected and once per advancing simulation second. A system clock, time zone or daylight-saving change takes effect on the next sample. Pausing the simulation holds the sample. Fixed time uses the selected hour and minute. Cycle mode starts at midnight and advances 720 civil seconds per simulation second. Fixed and cycle captures run entirely from their inputs. In cycle mode traffic arrivals sample the same civil timeline as lighting at each traffic tick. Freezing the clock holds the arrival rate while cars continue moving. Cycle Speed changes the rate from the current civil time, and unfreezing resumes from the held time.

`OceanDriveEnvironment` derives effective illumination from civil time, `OceanDriveWeather.Atmosphere`, and independent `OceanDriveCelestial` Sun and Moon trajectories. The scene publishes one environment value for its CPU raster, Metal raster, Metal path tracing, and atmospheric backdrop stages. Sun and Moon follow distinct inclined orbital arcs with independent lunar phase evolution (`~7.37` simulated days per lunar month in cycle mode) and dual directional lights. Increasing cloud coverage, density, haze, and precipitation attenuate direct sunlight and moonlight while shifting diffuse sky fill, atmospheric backdrop palette, analytical distance haze, and local cloud-plane shadow transmittance. Physical sky radiance and cloud shadows remain in the scene-agnostic `SkyField`, while `ASCIISky` maps uncovered sky cells to character-grid ASCII glyphs and colors (drifting cloud formations, overcast structural relief, and visible Sun and phased Moon disks) inside CPU raster resolve, Metal raster resolve, and Metal path-tracing resolve (`TraceScene.presentationSky`). The path tracer folds its night fill into the horizon and zenith radiance of the transport sky. Cloud cover still shapes that radiance. The ASCII compositor renders the continuous atmospheric background gradient behind uncovered cells and blends covered cells toward a dark neutral backing between glyph strokes during daylight and twilight. Artificial lights (neon signs, hotel windows, canopy/street lamps, and vehicle headlamps/taillamps) respond smoothly to civil time and filtered atmospheric gloom with asymmetric rise and fall rates. The road-lamp material switches at a daytime gloom threshold of 0.55. Ocean Drive publishes one seeded room-light state to all renderers: CPU raster relights cached street triangles when lighting or room states change, Metal raster reads room-state bits, and path tracing updates affected face materials and sampled area lights.

## Weather, sky, and atmosphere

Ocean Drive supplies the procedural ASCII sky in production. The paired Swift and
Metal sky resolves avoid slash, backslash, vertical bar and apostrophe so the
weather overlay can use those glyphs for recognizable rain and splashes.

Ocean Drive Options offers three rain modes. **Off** disables precipitation while preserving atmospheric variation (clouds, haze, wind, and sky lighting). **On** keeps raining with light-to-heavy variation over roughly 48 seconds. **Dynamic** follows seeded showers on a 102-second cycle coupled to aperiodic cloud, density, and haze regimes so cloud cover builds ahead of rainfall and lingers while surfaces dry. Existing saved false and true values select Off and On. For deterministic offscreen captures use `--rain-mode off|on|dynamic`, or diagnostic overrides `--weather-preset clear|partly-cloudy|hazy|overcast|light-rain|heavy-rain|post-rain`, `--weather-speed`, `--cloud-coverage`, `--cloud-density`, `--haze`, `--moon-phase`, and `--moon-angle`. The existing `--rain` flag selects On. Standalone diagnostics use the saver’s authored weather presets and solar defaults. Editing a preset keeps its other settings, including wind. Diagnostics stay in the standalone session and apply only while Ocean Drive is selected.

**Atmo Speed** (`--weather-speed` for captures) changes the rate of cloud and haze variation, their transitions, gloom filtering, and cloud drift. Speed changes preserve the atmospheric timeline position. Rain episodes, drop motion, and surface wetting and drying continue at simulation speed, and cloud formation still responds to upcoming rain. The Moon **Phase** and **Angle** controls can be set independently. Clearing Phase resumes evolution from the displayed phase. Clearing Angle immediately returns the Moon to its orbit for the current civil time and phase. For a reproducibly moonlit capture, specify `--moon-phase 0.52` explicitly.

```sh
build/asciine-render --scene ocean-drive --backend gpu --time-of-day 00:00 --rain-mode dynamic --seed 7 --times 5,28,35,55,75,80 --no-hud --out build/weather.png
build/asciine-render raytrace --scene ocean-drive --mode path-tracing --samples 4 --temporal bounded --visible-rain --time-of-day 14:00 --weather-preset heavy-rain --out build/storm-day.png
```

`OceanDriveWeather` advances on the CPU at 60 fixed ticks per simulation second. Precipitation, continuous cloud coverage/density, atmospheric haze, filtered ambient gloom, horizontal wind velocity, and integrated cloud/rain displacements are independent of civil time and the grid. The initial surface wetness is 55% of the starting intensity, followed by two simulated seconds that seed existing drops. On a running scene, mode changes slew toward the new target at up to 0.13 intensity units per second. Existing drops finish their lifetimes. Wetting is fastest on dry asphalt in heavy rain. A dry spell removes 0.013 wetness units per second, so fully saturated asphalt takes about 77 seconds to dry. Changing density or resizing a running view retains the weather, celestial, and traffic timelines.

Both adapters group the existing neon tubes, canopy strips and individual vehicle lamps by their mesh bounds. They project each group’s center mirrored about the local road height. Hotel lights use soft footprints. Vehicle reflections use the projected lens width and facing direction. Irregular horizontal glints break up the reflection below each lens and fade toward the viewer. The civil-time sample scales the light colors and each trip supplies its position, direction and brake intensity. A fixed grain pattern breaks the highlights into ASCII strokes. Only depth-winning asphalt receives them, leaving lane markings and nearer objects intact.

A second mirrored geometry pass could capture silhouettes and architectural details but would repeat draws and need a reflection target. The footprint method adds at most 72 projected lights (2,304 bytes of Metal light constants) and uses the existing grid resolve and targets. It can include a light outside the camera view or behind another object. It approximates the road beyond the crest and does not trace obstructions between lights and asphalt.

The curtain keeps four birth samples spaced a quarter-second apart. Each generation offsets its tiling and hashes the tile, generation and seed. Birth intensity determines admission and shifts the size distribution. Size determines fall speed and streak length. Individual drops have staggered starts, fade at both ends and live for 0.20–0.33 seconds. The accumulated horizontal wind since birth moves the drop. The same wind vector biases palm shear and frond rotation with a separate phase per rig. Wetness continuously scales the existing footprint colors and road darkening.

The CPU visits candidate tiles. Metal reconstructs the same candidates inside the existing grid resolve using at most 64 bytes of birth samples per draw. Tile dimensions scale with grid height. Distant rain appears over open background and pavement. Half the candidates are brighter foreground drops with two- or three-cell streaks once their tails have grown. These can cross buildings, vehicles and road markings. Neon and windows keep their emissive glyphs. Rain and pavement grain use view-local grid origins, so separately framed views can have seams. A future shared world can publish the same weather sample to multiple adapters.

While rain is falling, pavement cells caught in headlight beams can flash for five simulation ticks (about 83 ms). The flashes pick up the beam color and fade from `:` to `'`. Rain intensity controls how often they appear. The path-traced overlay uses the shadow-tested headlight contribution at the primary surface hit.

For raster road lighting, follow `RasterRoadLighting.reflectedLight` in Swift and `vehicleLightOnRoad` in Metal. Both reconstruct the road point from forward depth and the cell's unnormalized ray. For rain, CPU resolve draws the candidates in `RainDrawing`. Metal raster calls the rain helpers from `oceanDrive_resolve`, and path tracing calls them from `trace_ocean_overlay` after glyph resolve. See [Swift road lighting](../../Sources/Asciine/OceanDrive/Rendering/OceanDriveRoadLighting.swift), [Metal road lighting](../../Sources/Asciine/OceanDrive/Rendering/Shaders/OceanDriveRoadLighting.h), [CPU rain](../../Sources/Asciine/OceanDrive/Rendering/RainDrawing.swift), [raster resolve](../../Sources/Asciine/OceanDrive/Rendering/Shaders/OceanDrive.metal), and [trace overlay](../../Sources/Asciine/OceanDrive/Rendering/TraceShaders/OceanDriveTrace.metal).

Run `make check-weather` for headless mode, persistence, replay, trajectory and resource-bound checks. `swift test --filter OceanDriveContinuityTests` checks state preservation through resize. `make check-ocean-drive` compares rain glyphs and colors across CPU and Metal.
