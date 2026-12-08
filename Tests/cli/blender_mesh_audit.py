"""Distinguish exposed attachments and flat shading errors from intentional geometry."""

from pathlib import Path
import sys
from typing import Any

import bpy
from mathutils import Matrix

sys.path.insert(0, str(Path(__file__).resolve().parents[2]))
from Tools.blender.mesh_audit import check_components, check_triangles

paint = bpy.data.materials.new("Audit paint")
paint["asciine_body_paint"] = True
glass = bpy.data.materials.new("Audit windows")
glass["asciine_finish"] = 4
mirror = bpy.data.materials.new("Audit mirror glass")
materials = [paint, glass, mirror]
cube = [(x, y, z) for z in (-1, 1) for y in (-1, 1) for x in (-1, 1)]
faces = [(0, 2, 3, 1), (4, 5, 7, 6), (0, 1, 5, 4), (2, 6, 7, 3), (0, 4, 6, 2), (1, 3, 7, 5)]
for offset, expected in ((0.7, 0), (1.0, 1)):
    # The second box has an open bottom. Move that rim across the body's side.
    housing = [(x * 0.2 + offset, y * 0.2, 0.5 + z * 0.7) for x, y, z in cube]
    mesh = bpy.data.meshes.new("Audit attachment")
    mesh.from_pydata(cube + housing, [], faces + [tuple(i + 8 for i in f) for f in faces[1:]])
    for mat in materials:
        mesh.materials.append(mat)
    mesh.polygons[1].material_index = 1
    mesh.polygons[-1].material_index = 2
    assert len(check_components(mesh, materials, Matrix.Identity(4), "vehicle", False)) == expected
    bpy.data.meshes.remove(mesh)

mesh = bpy.data.meshes.new("Audit flat panel")
positions = [(0, 0, 0), (1, 0, 0), (0, 1, 0)]
mesh.from_pydata(positions, [], [(0, 1, 2)])
document: dict[str, Any] = {"triangles": [{"indices": [0, 1, 2]}]}
for normal, smooth, expected in (((0, 0, 1), False, 0), ((1, 0, 0), False, 1), ((1, 0, 0), True, 0)):
    document["vertices"] = [{"position": p, "normal": normal} for p in positions]
    mesh.polygons[0].use_smooth = smooth
    assert len(check_triangles(mesh, materials, document, False)) == expected
bpy.data.meshes.remove(mesh)
print("Mesh audit attachment and shading checks passed.")
