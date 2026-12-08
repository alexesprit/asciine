"""Opt into validated asset export for the current Blender session."""

from pathlib import Path

import bpy
from bpy.app.handlers import persistent

from Tools.blender.assets import export_loaded
from Tools.blender.scenes import SCENES

_exporting = False


@persistent
def asciine_export_after_save(_):
    global _exporting
    if _exporting or not bpy.data.filepath:
        return
    source = Path(bpy.data.filepath).resolve()
    _exporting = True
    try:
        scene = next((scene for scene in SCENES.values() if scene.asset_id(source) is not None), None)
        if scene is not None:
            export_loaded(scene, source)
    except Exception as error:
        print(f"Asciine export failed for {source.name}: {error}")
        if not bpy.app.background:

            def message(menu, _):
                menu.layout.label(text="Runtime asset kept. See the Blender system console.")

            bpy.context.window_manager.popup_menu(message, title="Asciine export failed", icon="ERROR")
    finally:
        _exporting = False


def enable():
    handlers = bpy.app.handlers.save_post
    for index in range(len(handlers) - 1, -1, -1):
        if handlers[index].__name__ == asciine_export_after_save.__name__:
            del handlers[index]
    handlers.append(asciine_export_after_save)
    print("Asciine export on save is enabled for this Blender session.")
