"""Check the reusable mesh reader with ordinary Blender objects and materials."""

from pathlib import Path
import sys

import bpy

sys.path.insert(0, str(Path(__file__).resolve().parents[2]))
from Tools.blender.mesh import MeshTriangles, evaluated_mesh

bpy.ops.wm.read_factory_settings(use_empty=True)
mesh = bpy.data.meshes.new("Panel data")
mesh.from_pydata([(0, 0, 0), (1, 0, 0), (1, 1, 0), (0, 1, 0)], [], [(0, 1, 2, 3)])
mesh.materials.append(bpy.data.materials.new("Ordinary material"))
panel = bpy.data.objects.new("Panel", mesh)
bpy.context.collection.objects.link(panel)
panel.location = (7, 8, 9)
panel.scale = (-2, 3, 1)

bpy.ops.mesh.primitive_cube_add()
cube = bpy.context.object
assert cube is not None
cube.name = "Beveled cube"
bevel = cube.modifiers.new("Bevel", "BEVEL")
assert isinstance(bevel, bpy.types.BevelModifier)
bevel.width = 0.1

with evaluated_mesh(cube) as (evaluated, mesh):
    cube_geometry = MeshTriangles(evaluated, mesh)
    assert len(list(cube_geometry)) > 12
    assert not cube_geometry.materials

with evaluated_mesh(panel) as (evaluated, mesh):
    panel_geometry = MeshTriangles(evaluated, mesh)
    assert [material.name for material in panel_geometry.materials if material is not None] == ["Ordinary material"]
    triangles = [[panel_geometry.corner_index(loop) for loop in loops] for _, loops in panel_geometry]
    assert len(triangles) == 2
    assert {tuple(position) for position, _, _ in panel_geometry.vertices} == {
        (7, 8, 9),
        (5, 8, 9),
        (5, 11, 9),
        (7, 11, 9),
    }
    assert all(normal == [0, 0, 1] for _, normal, _ in panel_geometry.vertices)
    for triangle in triangles:
        a, b, c = [panel_geometry.vertices[index][0] for index in triangle]
        assert (b[0] - a[0]) * (c[1] - a[1]) - (b[1] - a[1]) * (c[0] - a[0]) > 0

print("Shared Blender mesh extraction passed for modifiers, ordinary materials, and mirrored geometry.")
