"""Exercise evaluated Blender operations and authored meshes in real renderers."""

import argparse
import json
from pathlib import Path
import struct
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parents[2]))
from Tools.blender.assets import blender_command
from Tools.blender.scenes import SCENES


def render(path, mode, output, *options):
    return subprocess.run(
        [
            "build/asciine-render",
            "raytrace",
            "--scene",
            "ocean-drive",
            "--mode",
            mode,
            "--asset",
            str(path),
            "--freeze",
            "--time",
            "0",
            "--size",
            "320x200",
            "--out",
            str(output.with_suffix(".png")),
            "--diagnostics",
            str(output),
            *options,
        ],
        text=True,
        capture_output=True,
    )


def assert_rendered(path, root):
    options = ("--size", "640x404", "--denser") if path.stem == "LaneMarkings" else ()
    for mode in ("cpu", "raster", "path-tracing"):
        output = root / mode
        result = render(path, mode, output, *options)
        assert result.returncode == 0, result.stderr
        assert f"Loaded {path.absolute()}" in result.stdout, result.stdout
        tags = {word[0] for word in struct.iter_unpack("<I", (output / "tags.u32").read_bytes())}
        assert any(tags), (path, mode)
        if path.stem == "AddedFrondTriangle":
            posed = root / f"{mode}-posed"
            result = render(path, mode, posed, "--time", "6")
            assert result.returncode == 0, result.stderr
            depth_file = "normal-depth.f32" if mode == "path-tracing" else "depth.f32"
            assert (output / depth_file).read_bytes() != (posed / depth_file).read_bytes(), mode


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("blender")
    args = parser.parse_args()
    scene = SCENES["ocean-drive"]
    coupe = json.loads((scene.runtime / "Vehicles/Coupe.json").read_text())
    palm = json.loads((scene.runtime / "Vegetation/Palm.json").read_text())
    with tempfile.TemporaryDirectory() as directory:
        root = Path(directory)
        subprocess.run(
            [
                *blender_command(args.blender),
                "--python",
                "Tests/cli/blender_mesh.py",
                "--python",
                "Tests/cli/blender_mesh_audit.py",
                "--python",
                "Tests/cli/make_ocean_fixtures.py",
                "--",
                str(root),
            ],
            check=True,
        )
        fixtures = (
            ("Triangle", 1),
            ("ConcaveFlat", 3),
            ("Mixed", 6),
            ("Reordered", 6),
            ("Bevel", None),
            ("DecorativeVehicle", len(coupe["triangles"]) + 1),
            ("AddedFrondTriangle", len(palm["triangles"]) + 1),
        )
        for name, total in fixtures:
            path = root / f"{name}.json"
            mesh = json.loads(path.read_text())
            triangle_count = len(mesh["triangles"])
            assert triangle_count == total if total is not None else triangle_count > 12, (name, triangle_count, total)
            if name == "Reordered":
                for primitive in mesh["triangles"]:
                    a, b, c = [mesh["vertices"][i]["position"] for i in primitive["indices"]]
                    orientation = (b[2] - a[2]) * (c[0] - a[0]) - (b[0] - a[0]) * (c[2] - a[2])
                    assert orientation > 0
                assert len(mesh["vertices"]) < 3 * len(mesh["triangles"]), "Expected shared source vertices."
            if name == "Mixed":
                assert len({tuple(v["normal"]) for v in mesh["vertices"]}) > 1, "Expected split normals."
                assert {t["material"] for t in mesh["triangles"]} == {0, 1}
            if name == "ConcaveFlat":
                assert all(v["normal"][1] > 0.99 for v in mesh["vertices"])
            if name == "DecorativeVehicle":
                assert {t["lamp"] for t in mesh["triangles"] if "lamp" in t} == {1, 2, 3, 4}
                assert "lamp" not in mesh["triangles"][-1]
            if name == "AddedFrondTriangle":
                assert all(mesh["vertices"][i]["deformationPart"] == 1 for i in mesh["triangles"][-1]["indices"])
            with tempfile.TemporaryDirectory(dir=root) as output:
                assert_rendered(path, Path(output))
        for asset in map(scene.output_for, scene.discover()):
            with tempfile.TemporaryDirectory(dir=root) as output:
                assert_rendered(asset, Path(output))
    print("Blender compatibility and all authored assets passed on the three production renderers.")


if __name__ == "__main__":
    main()
