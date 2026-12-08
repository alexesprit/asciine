"""Create temporary Blender inputs for the production exporter checks."""

from pathlib import Path
import sys

import bmesh
import bpy

sys.path.insert(0, str(Path(__file__).resolve().parents[2]))
from Tools.blender.assets import export_loaded
from Tools.blender.scenes import SCENES

OUT = Path(sys.argv[sys.argv.index("--") + 1]).resolve()
SCENE = SCENES["ocean-drive"]


def material(name, finish, color):
    result = bpy.data.materials.new(name)
    result.use_nodes = True
    result["asciine_finish"] = finish
    assert result.node_tree is not None
    shader = next(node for node in result.node_tree.nodes if node.type == "BSDF_PRINCIPLED")
    base_color = shader.inputs["Base Color"]
    assert isinstance(base_color, bpy.types.NodeSocketColor)
    base_color.default_value = (*color, 1)  # pyright: ignore[reportAttributeAccessIssue]
    return result


def fixture(name, vertices, faces, *, scale=(1, 1, 1), smooth=False, custom=False):
    bpy.ops.wm.read_factory_settings(use_empty=True)
    mesh = bpy.data.meshes.new(name)
    mesh.from_pydata(vertices, [], faces)
    mesh.update()
    obj = bpy.data.objects.new(name, mesh)
    bpy.context.scene.collection.objects.link(obj)
    obj.scale = scale
    mesh.materials.append(material("Stucco", 3, (0.8, 0.4, 0.3)))
    mesh.materials.append(material("Glass", 4, (0.2, 0.5, 0.6)))
    for face in mesh.polygons:
        face.material_index = face.index % 2
        face.use_smooth = smooth
    if custom:
        mesh.normals_split_custom_set([(0, 0.6 if i % 2 else 0, 0.8) for i in range(len(mesh.loops))])
    return obj


def export(name, expect_failure=False):
    bpy.context.preferences.filepaths.save_version = 0
    source = OUT / f"{name}.blend"
    bpy.ops.wm.save_as_mainfile(filepath=str(source))
    bpy.ops.wm.open_mainfile(filepath=str(source), load_ui=False, use_scripts=False)
    if expect_failure:
        output = OUT / f"{name}.json"
        output.write_text("previous valid file")
        try:
            export_loaded(SCENE, source)
        except ValueError as error:
            if "singular" not in str(error):
                raise
        else:
            raise AssertionError("A zero-scale asset exported.")
        assert output.read_text() == "previous valid file"
    else:
        export_loaded(SCENE, source)


triangle = [(0, 0, 0), (1, 0, 0), (0, 1, 0)]
fixture("Triangle", triangle, [(0, 1, 2)])
export("Triangle")

notch = [(2, 2, 0), (1, 1, 0), (0, 2, 0), (0, 0, 0), (2, 0, 0)]
concave = fixture("ConcaveFlat", notch, [(0, 1, 2, 3, 4)])
concave["asciine_flat_samples"] = True
export("ConcaveFlat")

vertices = (
    triangle
    + [(1, -1, 0), (0, -1, 0)]
    + [
        (2, 0, 0),
        (3, 0, 0),
        (3.5, 0.8, 0),
        (2.5, 1.3, 0),
        (2, 0.8, 0),
    ]
)
faces = [(0, 1, 2), (0, 4, 3, 1), (5, 6, 7, 8, 9)]
fixture("Mixed", vertices, faces, scale=(2, 0.75, 1.5), smooth=True, custom=True)
export("Mixed")
order = list(reversed(range(len(vertices))))
fixture(
    "Reordered",
    [vertices[i] for i in order],
    [tuple(order.index(i) for i in face) for face in reversed(faces)],
    scale=(-2, 0.75, 1.5),
    smooth=True,
)
export("Reordered")
fixture("ZeroScale", triangle, [(0, 1, 2)], scale=(1, 0, 1))
export("ZeroScale", expect_failure=True)

bpy.ops.wm.read_factory_settings(use_empty=True)
bpy.ops.mesh.primitive_cube_add()
obj = bpy.context.object
assert obj is not None and isinstance(obj.data, bpy.types.Mesh)
obj.name = "Bevel"
obj.data.materials.append(material("Body", 3, (0.45, 0.6, 0.8)))
obj.data.materials.append(material("Trim", 4, (0.2, 0.2, 0.25)))
mod = obj.modifiers.new("Keep evaluated bevel", "BEVEL")
assert isinstance(mod, bpy.types.BevelModifier)
mod.width, mod.segments, mod.material = 0.15, 2, 1
export("Bevel")


def append_face(file, name, positions, *, slot=None):
    bpy.ops.wm.open_mainfile(filepath=str(file.resolve()))
    obj = bpy.context.scene.objects[file.stem]
    obj.name = name
    if slot is None:
        obj.data.materials.append(material("Decorative emission", 6, (0.2, 0.7, 0.4)))
        slot = len(obj.data.materials) - 1
    mesh = bmesh.new()
    try:
        mesh.from_mesh(obj.data)
        face = mesh.faces.new([mesh.verts.new(position) for position in positions])
        face.material_index = slot
        mesh.to_mesh(obj.data)
    finally:
        mesh.free()
    export(name)


append_face(
    SCENE.sources / "Vehicles/Coupe.blend",
    "DecorativeVehicle",
    [(1.8, -0.15, 1.2), (1.8, 0.15, 1.2), (2.05, 0.15, 1.2)],
)
append_face(
    SCENE.sources / "Vegetation/Palm.blend",
    "AddedFrondTriangle",
    [(1.4, 0, 7.4), (1.8, 0.1, 7.3), (1.7, 0.2, 7.7)],
    slot=2,
)


def check_export_on_save():
    from dataclasses import replace

    from Tools.blender.export_on_save import asciine_export_after_save, enable

    scene = replace(SCENE, sources=OUT / "Sources", runtime=OUT / "Runtime")
    SCENES["ocean-drive"] = scene
    coupe = SCENE.sources / "Vehicles/Coupe.blend"
    bpy.ops.wm.open_mainfile(filepath=str(coupe), load_ui=False, use_scripts=False)
    bpy.context.preferences.filepaths.save_version = 0

    enable()
    enable()
    assert bpy.app.handlers.save_post.count(asciine_export_after_save) == 1
    source = scene.sources / "Vehicles/Coupe.blend"
    source.parent.mkdir(parents=True)
    bpy.ops.wm.save_as_mainfile(filepath=str(source))
    output = scene.runtime / "Vehicles/Coupe.json"
    baseline = output.read_bytes()
    assert baseline == (SCENE.runtime / "Vehicles/Coupe.json").read_bytes()
    assert baseline == export_loaded(scene, source, OUT / "manual.json").read_bytes()

    bpy.ops.wm.open_mainfile(filepath=str(source), load_ui=False, use_scripts=False)
    model = bpy.context.scene.objects["Coupe"]
    model["asciine_front"] += 0.01
    bpy.ops.wm.save_as_mainfile(filepath=str(source))
    assert output.read_bytes() == baseline, "A rejected runtime asset replaced the last valid JSON."

    other = scene.sources / "Other/Coupe.blend"
    other.parent.mkdir(parents=True)
    bpy.ops.wm.save_as_mainfile(filepath=str(other))
    assert (scene.runtime / "Other/Coupe.json").read_bytes() != baseline
    assert output.read_bytes() == baseline
    assert scene.discover() == [other, source]

    outside = OUT / "Unregistered.blend"
    bpy.ops.wm.save_as_mainfile(filepath=str(outside))
    assert not outside.with_suffix(".json").exists()
    print("Save export passed for nested paths, duplicate stems, registration, and rejected updates.")


check_export_on_save()
