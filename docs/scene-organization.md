# Scene organization

Start in `Sources/Asciine/<Scene>/<Scene>Scene.swift`. The entry point owns the view's camera, implements its scene contracts, and supplies the backend adapters. Use the directory's spelling for scene-level names, including the plural in `SpheresScene`. The public Aquarium selection (`aquarium`) maps to `ReefScene`. Storage keys, CLI spellings and display labels have their own compatibility requirements.

| Location within the scene | Ownership | Example |
| --- | --- | --- |
| `World/` | Simulation state, time, environmental inputs and entity behavior | `Reef/World/Fish.swift`, `OceanDrive/World/OceanDriveWeather.swift` |
| `Geometry/` | Backend-independent shapes, rest poses, mesh data and construction | `Spheres/Geometry/SpheresGroundMesh.swift`, `OceanDrive/Geometry/PalmRig.swift` |
| `Rendering/` | One file per backend adapter, plus projection, draw preparation, shading and scene-specific effects | `Rendering/ReefCPU.swift`, `Rendering/ReefGPU.swift`, Ocean Drive's `LampReflections.swift` |
| `Rendering/Shaders/` | Scene Metal sources, private shader headers and grid program identity | `Spheres.metal` provides the scene entry points. Reef splits raster, resolve and geometry into three compilation units. |
| `Diagnostics/` | Scene-specific payloads, validation, application and summaries for development controls | `OceanDrive/Diagnostics/OceanDriveDiagnostics.swift` |
| `Assets/` | Authored resources owned and consumed by that scene | `OceanDrive/Assets/Sources/Vehicles/Coupe.blend` and `Assets/Runtime/Vehicles/Coupe.json`. |

Use `<Scene>CPU` and `<Scene>GPU` for the types returned by the backend factories. Keep a named component with its primary type or extension. Use domain names such as `StreetCar` and `PalmRig` when the domain identifies the component. Keep graphics-device resources with the adapter that owns them. Reef's Metal frame buffers belong beside `ReefGPU`, while its fish body profile belongs in `Geometry/`.

Use `<Scene>World` for a distinct world when the implementation needs one. `ReefWorld` advances an independent aquarium. `SpheresWorld` publishes state to multiple viewports, and the independent Spheres view advances its own clock. Ocean Drive keeps time and coordinates its traffic and weather models in `OceanDriveScene`. Its immutable street mesh is `OceanDriveGeometry`.

Create directories as components acquire those responsibilities. A small scene can keep its camera and backend factories in its entry point and its grid program declaration alongside the Metal sources. Split an entity's simulation from its drawing when they have separate consumers. For example, the headless traffic suite exercises `StreetCar`, `TrafficSettings` and `OceanDriveTraffic`. Projection, trip tags and lamp intensity live together in `Rendering/VehiclePose.swift`.

Keep an effect with its scene as long as it interprets that scene's materials, weather, entities or shader layout. Use shared rendering infrastructure for established cross-scene contracts and services such as grid targets, indexed buffers and the ASCII compositor. Keep the host responsible for scene selection and shared-session lifetime.

The shared `Geometry/` directory holds the indexed unit sphere used by all Spheres adapters and by Aquarium's traced eyes and bubbles. Each scene supplies its own placement, material and other geometry. See the [unit sphere](../Sources/Asciine/Geometry/UnitSphere.swift).

SwiftPM discovers engine, tool, and test sources recursively across `Sources/`, `Tools/`, and `Tests/`. Make organizes native build, shader, quality, verification, benchmark, Blender, and distribution rules under `Tools/make/` and links the `.saver` bundle and `build/asciine-host`. Periphery indexes the SwiftPM tool and host builds. See the [testing guide](testing.md) for scene filters and fixture placement. See the [rendering guide](scene-rendering.md) for runtime contracts and validation commands, and the [Aquarium](scenes/aquarium.md) and [Ocean Drive](scenes/ocean-drive.md) guides for scene-specific behavior.

## Output presentation ownership

Scene adapters resolve geometry, material appearance and glyphs. Shared grid
packing (`Rendering/CPUGrid.swift`, `Rendering/Shaders/Grid.h`) owns storage
representation, while `Rendering/Renderer.swift` coordinates backend resources
and the ordering of resolve, glow and composition. Path-trace output mapping and
glyph selection stay together in `Rendering/PathTracing/Shaders/PathTraceResolve.h`, after
transport and temporal filtering; they are not scene lighting calculations.

`ASCII/ASCIIPresenter.swift` and `ASCII/ASCII.metal` own atlas coverage and final
composition. `Host/AsciineView.swift` and `Host/EDRScreen.swift` own physical-display
capability, IOSurfaces and layer presentation. HDR is an output capability passed
through these existing owners, not a second scene material system. Reusable
packing and presentation mechanisms remain shared; scene-specific overlays keep
their scene adapters. See [HDR color domains and data flow](scene-rendering.md#experimental-hdredr-presentation)
for representations, intensity semantics and experimental limitations.

## Blender asset directories

Use each scene's `Assets/Sources/` for editable `.blend` files and `Assets/Runtime/` for generated resources. Ocean Drive uses `Buildings`, `Street`, `Vegetation`, and `Vehicles`. Choose categories that fit the scene and keep category and file names free of spaces for Make packaging. Preserve the exact spelling and relative path on both sides. The exporter replaces the extension and mirrors the full path below `Sources`. Runtime lookups also use the relative path, so two categories can have assets with the same name.

Register a Blender asset scene in [scenes.py](../Tools/blender/scenes.py) with its source and runtime roots, output extension, and scene adapter. The adapter encodes the loaded file in its runtime schema and validates the candidate before publication. It can reuse [mesh.py](../Tools/blender/mesh.py) for evaluated geometry and provide its own coordinate convention and authoring metadata. Bulk and individual export, byte-based freshness checks, and the opt-in save handler use that registration. Package only generated resources and retain their relative paths in the scene's bundle directory.

## Developing Metal shaders

Place scene raster shaders directly in `Rendering/Shaders/`. Register the scene directory name in `SHADER_SCENES` in `Tools/make/shaders.mk` and use the same name in its Swift `GridProgram(libraryName:)` singleton. Include `Grid.h` for shared cell writers and raster varyings. Keep scene-specific declarations in local headers. Reef's scene library also exports its trace deformation and backdrop kernels. Ocean Drive compiles its trace palm and overlay kernels separately from `Rendering/TraceShaders/`. See the [library rules](../Tools/make/shaders.mk).

The private trace shaders live in `Rendering/PathTracing/Shaders/` beside the Swift tracer. The single `PathTrace.metal` translation unit contains the primary kernel and path continuation. Its private headers group BSDF evaluation and sampling, area lights and MIS, medium transport, and surface-wave focusing. Temporal precedes resolve because deforming glyph stabilization consumes the temporal motion margin. Shared camera, grid, sky and transfer declarations remain in `Rendering/Shaders/`. See the [trace shader](../Sources/Asciine/Rendering/PathTracing/Shaders/PathTrace.metal) and [trace data flow](scene-rendering.md#trace-data-flow).

Keep the Swift buffer stride, offset and numeric constant checks when editing a shader interface. `Camera.swift` groups projection and the cell-center ray basis, mirrored by `Camera.h` in Metal. The headless shader constant suite imports `CameraConstants.h` and the Ocean Drive constants header to compare numeric values directly with Swift. See the [Swift camera](../Sources/Asciine/Rendering/Camera.swift), [Metal camera](../Sources/Asciine/Rendering/Shaders/Camera.h), and [constant checks](../Tests/AsciineEngineTests/Rendering/ShaderConstantTests.swift).

Run `make saver` with full Xcode and its Metal toolchain installed. If xcode-select points at Command Line Tools, set `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer` for the command so SwiftPM and Metal use the same Xcode selection. To rebuild one scene library, run e.g. `make build/Shaders/Reef.metallib`. Each translation unit produces an AIR object and a dependency file tracking its included headers. The build links the shared grid kernels into every scene library. Grid and scene units use safe math with contraction disabled. Each scene also has a `-legacy.metallib` for macOS 13–14, where disabling fast math selected precise single-precision functions. On macOS 15 and newer the renderer used safe math with the default fast functions. ASCII presentation compiles separately with default math options.

The saver carries the scene libraries and the ASCII library under `Contents/Resources/Shaders/`, and the exported Ocean Drive meshes under `Contents/Resources/OceanDrive/<category>/`. Standalone render and lifecycle tools expect `Shaders/` and `OceanDrive/` beside the executable. Copy those directories with either tool when relocating it. The host and benchmark runners use the loaded saver's resources. Headless weather and traffic tests run without shader artifacts.
