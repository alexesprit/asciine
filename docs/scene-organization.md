# Scene organization

Start in `Sources/Asciine/<Scene>/<Scene>Scene.swift`. The entry point owns the view's camera, implements its scene contracts, and supplies the backend adapters. Use the directory's spelling for scene-level names, including the plural in `SpheresScene`. The public Aquarium selection (`aquarium`) maps to `ReefScene`. Storage keys, CLI spellings and display labels have their own compatibility requirements.

| Location within the scene | Ownership | Example |
| --- | --- | --- |
| `World/` | Simulation state, time, environmental inputs and entity behavior | `Reef/World/Fish.swift`, `OceanDrive/World/OceanDriveWeather.swift` |
| `Geometry/` | Backend-independent shapes, rest poses, mesh data and construction | `Spheres/Geometry/SphereMesh.swift`, `OceanDrive/Geometry/PalmRig.swift` |
| `Rendering/` | One file per backend adapter, plus projection, draw preparation, shading and scene-specific effects | `Rendering/ReefCPU.swift`, `Rendering/ReefGPU.swift`, Ocean Drive's `LampReflections.swift` |
| `Rendering/Shaders/` | Scene Metal sources, private shader headers and grid program identity | `Spheres.metal` provides the scene entry points. Reef splits raster, resolve and geometry into three compilation units. |
| `Assets/` | Authored resources owned and consumed by that scene | Add when a scene has a resource to package. All three current scenes generate their geometry in code. |

Use `<Scene>CPU` and `<Scene>GPU` for the types returned by the backend factories. Keep a named component with its primary type or extension. Use domain names such as `StreetCar` and `PalmRig` when the domain identifies the component. Keep graphics-device resources with the adapter that owns them. Reef's Metal frame buffers belong beside `ReefGPU`, while its fish body profile belongs in `Geometry/`.

Use `<Scene>World` for a distinct world when the implementation needs one. `ReefWorld` advances an independent aquarium. `SpheresWorld` publishes state to multiple viewports, and the independent Spheres view advances its own clock. Ocean Drive keeps time and coordinates its traffic and weather models in `OceanDriveScene`. Its immutable street mesh is `OceanDriveGeometry`.

Create directories as components acquire those responsibilities. A small scene can keep its camera and backend factories in its entry point and its grid program declaration alongside the Metal sources. Split an entity's simulation from its drawing when they have separate consumers. For example, the headless traffic target compiles `StreetCar`, `TrafficSettings` and `OceanDriveTraffic`. Projection, trip tags and lamp intensity live together in `Rendering/VehiclePose.swift`.

Keep an effect with its scene as long as it interprets that scene's materials, weather, entities or shader layout. Use shared rendering infrastructure for established cross-scene contracts and services such as grid targets, indexed buffers and the ASCII compositor. Keep the host responsible for scene selection and shared-session lifetime.

The saver, render tool and Periphery discover scene Swift sources recursively. SwiftPM discovers the engine recursively for the headless suites. Check the narrower Make inputs when moving a dependency of the configuration or benchmark CLI. See the [testing guide](testing.md) for scene filters and fixture placement. See the [rendering guide](scene-rendering.md) for runtime contracts and validation commands.

## Developing Metal shaders

Place a scene's `.metal` files directly in its `Rendering/Shaders/` directory. Register the scene directory name in `SHADER_SCENES` in the Makefile and use the same name in its Swift `GridProgram(libraryName:)` singleton. Include `Grid.h` for shared cell writers and raster varyings. Keep scene-specific declarations in local headers. Maintain the Swift buffer stride, offset and numeric constant checks when editing a shader interface. The headless shader constant suite imports the original camera and Ocean Drive headers to compare their values directly with Swift.

Run `make saver` with Xcode 16 or newer and its Metal toolchain installed. If xcode-select points at Command Line Tools, set `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer` for the command, or set `METAL_XCRUN='env DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcrun'` to select Xcode only for Metal. To rebuild one scene library, run e.g. `make build/Shaders/Reef.metallib`. Each translation unit produces an AIR object and a dependency file tracking its included headers. The build links the shared grid kernels into every scene library. Grid and scene units use safe math with contraction disabled. Each scene also has a `-legacy.metallib` for macOS 13–14, where disabling fast math selected precise single-precision functions. On macOS 15 and newer the renderer used safe math with the default fast functions. ASCII presentation compiles separately with default math options.

The saver carries the scene libraries and the ASCII library under `Contents/Resources/Shaders/`. Standalone render and lifecycle tools expect `Shaders/` beside the executable. Copy that directory with either tool when relocating it. The host and benchmark runners use the loaded saver's resources. Headless weather and traffic tests run without shader artifacts.
