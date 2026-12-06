# Scene rendering

Asciine renders Aquarium, Spheres and Ocean Drive through the same ASCII grid and compositor. Aquarium animates fish, anemones and bubbles. Spheres draws three moving instances of a single sphere mesh above a ground plane. Its fixed camera and directional light make geometry and shading differences easy to see.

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

## Ocean Drive

Ocean Drive is a fixed perspective view of four fictional hotels across a coastal road. Choose **Ocean Drive** in Options or use the configuration CLI. The two capture commands use seed 7 and frame the same buildings at different aspect ratios and densities.

```sh
Tools/asciine config set --scene ocean-drive --backend gpu --display-mode independent
make build/asciine-render
build/asciine-render --scene ocean-drive --backend gpu --seed 7 --size 960x600 --scale 2 --times 0 --no-hud --out build/ocean-normal.png
build/asciine-render --scene ocean-drive --backend cpu --seed 7 --size 1280x720 --scale 2 --denser --times 0 --no-hud --out build/ocean-denser.png
build/asciine-render snapshot capture build/ocean-snapshots local --scene ocean-drive
make check-ocean-drive
```

Snapshot capture requires a new directory and writes both backends' intermediate stages and composites at three fixed ticks. Palms bend in a light breeze. Repeating a capture with the same seed and simulation time reproduces the same pose. The parity check exercises fixed-seed mesh generation, near clipping, road depth, visible materials and per-cell CPU/GPU agreement.

`OceanDriveGeometry` generates indexed faces in metres with Y up. Hotels 10–13 face +Z along an X-axis street. The curb is at Z = 2.25 and the two lane centers are at Z = 4 and 7.5. Windows, fins, canopies and the sunrise marquee belong to their hotel. The seed controls window light, palms and the distant roofline. `OceanDriveLens` owns the eye position, direction, focal length and framing independently of this layout.

The CPU adapter clips triangles at 0.05 metres and prepares projected triangles for its view. It uses reciprocal depth for screen-space interpolation and restores forward distance for diagnostics. Metal uses the same camera matrix helper and indexed-buffer helper as Spheres. The street draw clips in homogeneous coordinates and writes forward distance divided by 64 to the existing depth attachment. The fixed camera keeps the farthest vertex inside that range. Both adapters shade from the same face normals, pigments and finish tags and resolve through the standard glyph atlas, glow blur and compositor. Buildings retain their projected geometry as the lighting changes. Palm fronds use two-sided diffuse lighting and the trunk uses one-sided lighting. Each palm has an anchored lower trunk, a bending upper section and independently swaying fronds. The CPU poses and reprojects the moving faces. Metal retains the rest mesh, face normals and part parameters on the device. Its vertex shader applies the same world-space rotation or shear and inverse-transpose normal transform before lighting and projection. Palm animation uploads simulation time, wind strength and the horizontal weather wind vector each frame. The scene-local wind intensity scales motion, with zero restoring the rest pose. Neon, including vehicle lamps, and lit hotel windows seed Ocean Drive’s glow. A peak RGB channel above 0.70 starts a smooth bright-pass, so saturated signs retain their hue. The glow spreads two columns and one row around those sources. All scenes composite status and performance glyphs after the scene blur.

Ocean Drive uses open traffic in two right-hand lanes. The hotel-side lane at Z = 4 runs west and the outer lane at Z = 7.5 runs east. Cars enter nose-first at X = −24 or +68 and leave once their rear bumper clears the opposite boundary. The western entrance is behind the camera and the distant road slopes below the crest. Each admission gets a new trip ID and a desired speed between 3.6 and 8.2 m/s. The fleet has 38 equally likely appearances. Coupes, wagons, five-door hatchbacks, and five-door liftbacks each have eight paint colors. SUVs come in sage, pearl, smoky plum, and sand. A low, wedge-shaped sports car in scarlet or pearl white accounts for about one in 19 trips.

`OceanDriveTraffic` advances at 60 fixed ticks per simulation second. It takes lane coordinates, per-lane arrival intervals, footprints, speed range, clearance, time headway, acceleration and comfort-braking limits and capacity from `TrafficSettings`. Ocean Drive schedules arrivals independently for each lane at intervals of 150–380 ticks. A due arrival waits until there is entry clearance and a free place among the lane’s eight positions. A blocked entrance holds one pending arrival. Normal scene startup runs 30 seconds of seeded traffic so that the first image already contains passing vehicles.

Within each lane the simulation updates cars from front to back. A follower targets its leader's speed plus a correction for the difference between actual and desired bumper clearance. Desired clearance is 1.6 metres plus 1.1 seconds of travel at the follower's current speed. Normal braking is limited to 2.8 m/s². If that rate would leave too little clearance at the end of the tick, the follower brakes harder, just enough to preserve the required gap behind the leader’s updated rear bumper. Rear lamps brighten in proportion to measured deceleration. Headlamps follow the environment’s vehicle-light intensity. Braking modulates the rear lamps within that intensity.

The model uses the project’s seeded RNG and has no graphics or host dependencies. The two render adapters read the same published cars. Both use the scene's lane-to-world pose, trip owner and lamp intensity. Meshes and Metal buffers for all appearances are built once. Metal draws the static street and then the active cars with small per-draw constants. CPU projects visible cars from the same mesh library. Logical trip IDs are 64-bit; the diagnostic grid uses 16-bit owner tags. Multiple views could sample a single model at a shared tick. Ocean Drive currently uses independent scenes.

Reef and independent Spheres retain their six-hour simulation-time restart to limit loss of precision in their Float clocks. Ocean Drive uses Double elapsed seconds and integer weather and traffic ticks, so it can keep its running street across the six-hour boundary and viewport changes. Stateful live scenes discard elapsed time beyond six ticks per callback. Shared analytical Spheres evaluates its full scheduled tick directly. Capture advances explicitly and civil lighting samples local wall time independently on live resumption.

Run `make check-traffic` for the headless simulation suite. It uses the SwiftPM engine target and runs without a Metal device or display. The fixtures can supply explicit initial cars and close a lane to new arrivals. `swift test --filter OceanDriveGeometryTests` checks graded lamp anchors and entry and exit visibility. `make check-ocean-drive` checks render parity and brake-light behavior.

Use `ASCIINE_OCEAN_NO_TRAFFIC=1` when capturing a Phase 1 comparison. The seed still reproduces the same architecture and palms. At Normal density, nearer vehicles show separate wheels and lamps while distant vehicles resolve to a few cells. A moving camera would also require refreshing the CPU projection cache and checking the far depth bound. Fine roof and window details read best at Denser density.

### Boulevard time

Ocean Drive follows local civil time in the saver. In Options, **Boulevard time** selects local time, a fixed hour, or a two-minute cycle. The configuration CLI accepts any minute on the 24-hour clock. Offscreen rendering and snapshots default to midnight, which reproduces the original night composition.

```sh
Tools/asciine config set --scene ocean-drive --ocean-time local
Tools/asciine config set --scene ocean-drive --ocean-time 18:30
build/asciine-render --scene ocean-drive --ocean-time 06:00 --times 4 --no-hud --out build/dawn.png
build/asciine-render --scene ocean-drive --ocean-time cycle --times 0,30,60,90 --no-hud --out build/cycle.png
```

`OceanDriveClock` reads the injected date in the current calendar and time zone when local mode is selected and once per advancing simulation second. A system clock, time zone or daylight-saving change takes effect on the next sample. Pausing the simulation holds the sample. Fixed time uses the selected hour and minute. Cycle mode starts at midnight and advances 720 civil seconds per simulation second. Both capture modes run entirely from their inputs.

`OceanDriveEnvironment` maps civil seconds onto a periodic artistic solar curve. The scene publishes one value for its adapters and sky compositor. Daylight moves across the street, the sky and diffuse tint warm near the horizon, and window, sign, sidewalk canopy and vehicle lights fade on separate curves. Between glyph strokes, covered cells blend toward a dark neutral backing during daylight and twilight. Open sky retains the gradient. At night the backing fades out completely. Window locations stay seeded. The CPU relights cached street triangles and the Metal adapter uploads light constants alongside the wind and vehicle poses.

### Rain and wet asphalt

Ocean Drive Options offers three rain modes. **Off** starts dry. **On** keeps raining with light-to-heavy variation over roughly 48 seconds. **Dynamic** follows seeded showers on a 102-second cycle, with varying peaks, gradual onset and retreat, and roughly 22–40 seconds between episodes. Existing saved false and true values select Off and On. For deterministic offscreen captures use `--rain-mode off|on|dynamic`. The existing `--rain` flag selects On.

```sh
build/asciine-render --scene ocean-drive --backend gpu --ocean-time 00:00 --rain-mode dynamic --seed 7 --times 5,28,35,55,75,80 --no-hud --out build/weather.png
```

`OceanDriveWeather` advances on the CPU at 60 fixed ticks per simulation second. Precipitation, horizontal wind velocity and integrated displacement are independent of the grid. The initial surface wetness is 55% of the starting intensity, followed by two simulated seconds that seed existing drops. On a running scene, mode changes slew toward the new target at up to 0.13 intensity units per second. Existing drops finish their lifetimes. Wetting is fastest on dry asphalt in heavy rain. A dry spell removes 0.013 wetness units per second, so fully saturated asphalt takes about 77 seconds to dry. Changing density or resizing a running view retains the simulation and its seed. Civil-time lighting follows the usual clock throughout.

Both adapters group the existing neon tubes, canopy strips and individual vehicle lamps by their mesh bounds. They project each group’s center mirrored about the local road height. Hotel lights use soft footprints. Vehicle reflections use the projected lens width and facing direction. Irregular horizontal glints break up the reflection below each lens and fade toward the viewer. The civil-time sample scales the light colors and each trip supplies its position, direction and brake intensity. A fixed grain pattern breaks the highlights into ASCII strokes. Only depth-winning asphalt receives them, leaving lane markings and nearer objects intact.

A second mirrored geometry pass could capture silhouettes and architectural details but would repeat draws and need a reflection target. The footprint method adds at most 72 projected lights (2,304 bytes of Metal light constants) and uses the existing grid resolve and targets. It can include a light outside the camera view or behind another object. It approximates the road beyond the crest and does not trace obstructions between lights and asphalt.

The curtain uses four half-second birth samples. Each generation offsets its tiling and hashes the tile, generation and seed. Birth intensity determines admission and shifts the size distribution. Size determines fall speed and streak length. Individual drops have staggered starts, fade at both ends and live for 0.72–1.20 seconds. The accumulated horizontal wind since birth moves the drop. The same wind vector biases palm shear and frond rotation with a separate phase per rig. Wetness continuously scales the existing footprint colors and road darkening.

The CPU visits candidate tiles. Metal reconstructs the same candidates inside the existing grid resolve using at most 64 bytes of birth samples per draw. Tile dimensions scale with grid height. Road markings and other geometry mask the curtain. Rain and pavement grain use view-local grid origins, so separately framed views can have seams. A future shared world can publish the same weather sample to multiple adapters.

Run `make check-weather` for headless mode, persistence, replay, trajectory and resource-bound checks. `swift test --filter OceanDriveContinuityTests` checks state preservation through resize. `make check-ocean-drive` compares rain glyphs and colors across CPU and Metal.

## Scene and backend responsibilities

For source locations and type names, see the [scene organization guide](scene-organization.md).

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

A live session samples monotonic elapsed time at 60 ticks per second on the main run loop. Spheres evaluates three analytic trajectories once per revision. The views read the published time and centers on that thread and encode the current constants into their own command buffers. A slow or faster display may skip or repeat a revision. Displays are presented independently. Offscreen capture selects a single tick for the entire arrangement.

The group follows a smooth path between display centers in fixture order, with independent horizontal and vertical motion for each ball. Corners and gaps have ordinary world coordinates. A crossing remains visible wherever a display covers the geometry. A layout change starts the next path at the current offset and preserves the simulation clock.

Native membership is process-local. Identifiable active full-sized views on different screens can start a group during a saver activation. Subsequent views join the group, and a remaining view can continue after a peer leaves. Detached or unidentified screens, isolated hosts and preview views use independent scenes. AppKit screen-change notifications refresh layout metadata. The final participating view releases the timer when it stops or leaves. Host diagnostics and observed processes do not establish a fixed macOS process-per-display contract.

A future aquarium world could use the supplied region list to select visible habitat tiles, seed those tiles with stable reef and fish identities, and retain fish traveling through uncovered space. Layout updates could add newly visible habitat without regenerating established tiles. Each aquarium adapter would then project that common state with its own lens and manage its own render buffers. Population, persistence and reef placement belong in the aquarium scene.

## Select Metal path tracing

In Options, select **GPU** and **Path tracing** for Spheres or Ocean Drive.
The path-tracing preset uses four samples per cell, two bounces and adaptive
glyph stabilization. The saver uses the existing density and frame limit.

```sh
Tools/asciine config set --scene spheres --backend gpu --technique path-tracing
Tools/asciine config show
make build/asciine-render
build/asciine-render --scene ocean-drive --backend gpu --technique path-tracing \
  --rain-mode on --ocean-time 00:00 --times 7.25 --out build/ocean-trace.png
```

Path tracing requires macOS 14 or later, Metal ray tracing and an Apple9
GPU family. When a stored request is unavailable, the saver uses
rasterization on the selected backend and reports the reason. The Options
pane and config CLI show the effective technique. The capture tool reports
an unsupported request as an error. Older settings default to rasterization.

Run `make check-raytrace` for deterministic captures and real Metal fixture
checks, and `make check-raytrace-host` for packaged saver and Options
coverage on a supported Mac with an awake display. The `raytrace` subcommand
uses the same engine for intermediate captures, sampling controls and
benchmarks.
