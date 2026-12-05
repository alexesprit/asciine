---
name: scene-development
description: Develop and refactor Asciine screensaver scenes. Use when adding a scene, placing simulation or geometry, implementing scene-specific CPU and Metal drawing, or validating scene behavior across backends and viewports.
---

# Asciine scene development

Work from the Asciine checkout. Read `docs/scene-organization.md` for ownership and `Sources/Asciine/Rendering/SceneRendering.swift` for the current contracts. Use `docs/scene-rendering.md` for grid attachments, capture options and spanning behavior.

## Place the component

Use the exact directory spelling in scene-level types. Under `Sources/Asciine/<Scene>/`, keep the camera, view configuration and backend factories in `<Scene>Scene.swift`. Keep `Rendering/<Scene>CPU.swift` and `Rendering/<Scene>GPU.swift` separate. Both adapters draw the same published scene state. Advance the simulation from its lifecycle owner so drawing a second view or backend cannot advance time twice.

| When the component owns | Put it in |
| --- | --- |
| Simulation state, entity behavior, clocks or environmental state | `World/`. Use `<Scene>World` when a distinct world exists. |
| Backend-independent shapes, mesh construction or rest poses | `Geometry/` |
| View projection, device buffers, material preparation, drawing or effects | `Rendering/` |
| Native Metal sources, scene-local headers and the Swift grid program declaration | `Rendering/Shaders/` |
| Authored resources consumed by this scene | `Assets/`. Verify resource packaging and lookup when adding one. |

Create only the directories the implementation uses. Name domain components for what they represent. Keep effects that interpret a scene's materials or entities with that scene. Reuse the shared grid, indexed buffers and ASCII compositor for their existing services.

## Choose an example by ownership

- **Reef** shows the boundary within one entity. `Reef/World/Fish.swift` advances the fish, `Reef/Geometry/FishProfile.swift` describes its shape, and `Reef/Rendering/FishDrawing.swift` projects it. Metal buffer preparation lives beside the adapter in `ReefGPUFrameGeometry.swift`. The independent view owns a `ReefWorld`.
- **Spheres** shows a small scene with two lifetimes. Both backends draw `Spheres/Geometry/SphereMesh.swift`. The independent scene advances its own clock. For spanning, `Spheres/World/SpheresWorld.swift` evaluates one shared tick and supplies a render scene per viewport. Keep each viewport's camera, projection and draw resources local.
- **Ocean Drive** shows how to keep a model headless. `OceanDrive/World/OceanDriveTraffic.swift` advances cars from lane and vehicle data. `OceanDrive/Rendering/VehiclePose.swift` maps those cars into world space and supplies render tags. Weather state lives in `World/OceanDriveWeather.swift`, while projected lamp reflections live in `Rendering/LampReflections.swift`. The independent scene coordinates these models and retains them when reframing.

## Wire and verify

For a new scene, follow `SceneChoice` in `Rendering/RenderBackend.swift` and construction in `Rendering/SceneFactory.swift` (both under `Sources/Asciine/`). Trace selection through settings, CLI and offscreen capture. Choose a stable external identifier. Preserve existing identifiers when renaming internal types, including `aquarium` for Reef and `ocean-drive` for Ocean Drive. Enable spanning only for a scene that implements the shared-world lifecycle.

Add a new scene root to `SCENE_SOURCES` in the Makefile. Nested Swift files under listed roots are discovered recursively. When moving model or settings code, also inspect the explicit headless and config CLI inputs. Exercise the normal factory and build paths as well as the isolated model.

For a GPU scene, put native `.metal` files directly under `Rendering/Shaders/`. Register its name in `SHADER_SCENES` and use the same name for its Swift `GridProgram(libraryName:)` singleton. Include `Grid.h` for shared shader types and cell writers. Keep scene-specific helpers in local headers and keep pipeline creation and bindings in Swift. Follow the native shader section of `docs/scene-organization.md` for compiler selection, header dependencies, math variants and resource layout. Check shader changes with `make saver`, the scene's parity and snapshot checks, and `make ci`.

For behavior-preserving rendering or simulation changes, capture deterministic output before editing. Follow the checkout's `AGENTS.md` visual workflow on the same Metal-capable Mac. Keep the printed pre-change candidate and compare against it after editing. `docs/visual-regression.md` describes fixtures and tolerances. Keep release references read-only.

Choose checks for the affected paths, then use `make ci` for full integration:

- Reef uses `make check-reef` for CPU/Metal parity and `make check-visual` for release snapshots.
- Spheres uses `make check-spheres` for parity, spanning and snapshots. `make check` exercises host and Shared World lifecycle.
- Ocean Drive uses `make check-traffic` and `make check-weather` for headless behavior, and `make check-ocean-drive` for render parity and capture options. For a before/after comparison, use `build/asciine-render snapshot capture <new-directory> <label> --scene ocean-drive` before editing and `make check-visual VISUAL_SCENE=ocean-drive VISUAL_REFERENCE=<pre-change-directory>` after editing.
