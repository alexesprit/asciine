---
name: scene-development
description: Develop and refactor Asciine screensaver scenes. Use when adding a scene, placing simulation or geometry, implementing scene-specific CPU and Metal drawing, or validating scene behavior across backends and viewports.
---

# Asciine scene development

Use the [scene organization guide](../../../docs/scene-organization.md) to place code and the [rendering guide](../../../docs/scene-rendering.md) for backend, time, capture, and display contracts. Check the current interfaces in [SceneRendering.swift](../../../Sources/Asciine/Rendering/SceneRendering.swift).

## Place the component

Keep simulation and entity behavior in `World/`, backend-independent mesh construction in `Geometry/`, and drawing and device resources in `Rendering/`. The scene entry point supplies the camera, view configuration, and backend adapters. Advance the simulation from its lifecycle owner so rendering another backend or viewport cannot advance time twice.

Ocean Drive's traffic model is an example of a headless world whose published state drives both adapters. For work on its Blender assets, materials, or Asset Preview, use the [Ocean Drive reference](../../../docs/scenes/ocean-drive.md#edit-ocean-drive-models-in-blender). Use the [asset directory convention](../../../docs/scene-organization.md#blender-asset-directories) when registering assets for a scene.

## Wire a scene

- Follow `SceneChoice` in [RenderBackend.swift](../../../Sources/Asciine/Rendering/RenderBackend.swift) and construction in [SceneFactory.swift](../../../Sources/Asciine/Rendering/SceneFactory.swift). Trace settings, CLI, and offscreen capture. Preserve stable identifiers across internal renames, such as `aquarium` for Reef. Enable spanning only when the scene implements the shared-world lifecycle.
- SwiftPM discovers files under `Sources/Asciine` automatically for the engine, tools, and tests. When editing a settings key or CLI option, update `Sources/Asciine/Host/Settings.swift`, `SettingsSheet.swift`, and `Tools/config/main.swift` together.
- Follow the [Metal shader conventions](../../../docs/scene-organization.md#developing-metal-shaders) when registering a library. Exercise the normal factory and build paths as well as the isolated model.

## Verify behavior

For behavior-preserving rendering or simulation changes, capture deterministic output before editing. Follow [AGENTS.md](../../../AGENTS.md) and the [visual regression guide](../../../docs/visual-regression.md) for the scene's reference workflow and keep release references read-only.

Choose headless, backend parity, snapshot, or host checks according to the affected behavior. The [testing guide](../../../docs/testing.md) lists the commands and scene filters. Run `make ci` for full integration without historical captures. New scenes reuse the existing snapshot capture/comparison tool and `make check-visual VISUAL_SCENE=<scene>`. Approved references belong in Git-ignored `Tests/visual/reference/<scene>/` and remain read-only; temporary captures and reports belong under `build/`. Never generate or approve a replacement reference to make a failing check pass.
