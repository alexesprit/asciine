"""Verify strict loading and geometry usage through the production render tool."""

import json
from pathlib import Path
import struct
import subprocess
import tempfile


RUNTIME = Path("Sources/Asciine/OceanDrive/Assets/Runtime")


def render(path, mode, output, *options):
    return subprocess.run(
        ["build/asciine-render", "raytrace", "--scene", "ocean-drive", "--mode", mode,
         "--asset", str(path), "--freeze", "--time", "0", "--size", "320x200",
         "--out", str(output.with_suffix(".png")), "--diagnostics", str(output), *options],
        text=True, capture_output=True,
    )


def main():
    with tempfile.TemporaryDirectory() as directory:
        root = Path(directory)
        asset = root / "Triangle.json"
        document = {
            "version": 1,
            "kind": "street",
            "vertices": [
                {"position": position, "normal": [0, 0, 1]}
                for position in [[0, 0, 0], [1, 0, 0], [0, 1, 0]]
            ],
            "triangles": [{"indices": [0, 1, 2], "material": 0}],
            "materials": [{"finish": 3, "pigment": [1, 0.5, 0.25]}],
            "surfaces": [],
        }
        asset.write_text(json.dumps(document))
        for mode in ("cpu", "raster", "rt4"):
            output = root / mode
            result = render(asset, mode, output)
            assert result.returncode == 0, result.stderr
            assert f"Loaded {asset}" in result.stdout, result.stdout
            tags = {word[0] for word in struct.iter_unpack("<I", (output / "tags.u32").read_bytes())}
            assert tags == {0, 0x103}, (mode, tags)

        document["triangles"][0]["indices"][2] = 100
        asset.write_text(json.dumps(document))
        result = render(asset, "raster", root / "invalid")
        assert result.returncode != 0 and f"{asset}: triangle 0" in result.stderr, result.stderr
        asset.unlink()
        result = render(asset, "raster", root / "missing")
        assert result.returncode != 0 and str(asset) in result.stderr, result.stderr

        coupe = json.loads((RUNTIME / "Vehicles/Coupe.json").read_text())
        coupe["vehicle"]["front"] += 0.01
        asset.write_text(json.dumps(coupe))
        validate = ["build/asciine-render", "validate-ocean-asset", str(asset)]
        subprocess.run(validate, check=True, capture_output=True)
        result = subprocess.run([*validate, "--bundled", "Vehicles/Coupe"], capture_output=True, text=True)
        assert result.returncode != 0 and "dimensions differ from traffic settings" in result.stderr, result.stderr
        for asset_id, message in [("Coupe", "relative to Assets/Runtime"), ("vehicles/Coupe", "exact case")]:
            result = subprocess.run([*validate, "--bundled", asset_id], capture_output=True, text=True)
            assert result.returncode != 0 and message in result.stderr, result.stderr

        palm = json.loads((RUNTIME / "Vegetation/Palm.json").read_text())
        palm["palm"]["hinge"][1] += 0.05
        asset.write_text(json.dumps(palm))
        result = subprocess.run(validate, capture_output=True, text=True)
        assert result.returncode != 0 and "must meet at the hinge" in result.stderr, result.stderr

        coupe_path = (RUNTIME / "Vehicles/Coupe.json")
        for mode in ("cpu", "raster", "rt4"):
            output = root / f"wet-coupe-{mode}"
            result = render(coupe_path, mode, output, "--rain-mode", "on")
            assert result.returncode == 0, result.stderr
            tags = {word[0] for word in struct.iter_unpack("<I", (output / "tags.u32").read_bytes())}
            assert 0x102 in tags and any(tag >> 8 >= 64 for tag in tags), (mode, tags)
    print("Strict asset loading and real CPU, Metal raster and Metal trace rendering passed.")


if __name__ == "__main__":
    main()
