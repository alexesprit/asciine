"""Explicit registration for scenes with Blender-authored assets."""

from pathlib import Path

from Tools.blender.assets import AssetScene


ROOT = Path(__file__).resolve().parents[2]
OCEAN_DRIVE_ASSETS = ROOT / "Sources/Asciine/OceanDrive/Assets"
SCENES = {
    "ocean-drive": AssetScene(
        OCEAN_DRIVE_ASSETS / "Sources",
        OCEAN_DRIVE_ASSETS / "Runtime",
        ".json",
        "Tools.blender.ocean_drive.exporter",
    ),
}
