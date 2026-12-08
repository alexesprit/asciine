"""Read evaluated, indexed triangle geometry from Blender meshes."""

from collections.abc import Callable, Iterable
from contextlib import contextmanager
import math

import bpy
from mathutils import Vector


def _vector_list(vector: Vector) -> list[float]:
    return [vector.x, vector.y, vector.z]


def finite(vector: Iterable[float]) -> bool:
    return all(math.isfinite(value) for value in vector)


def unit(vector, description):
    if not finite(vector) or vector.length_squared == 0:
        raise ValueError(f"{description} has a zero or nonfinite normal or axis.")
    return vector.normalized()


@contextmanager
def evaluated_mesh(model):
    depsgraph = bpy.context.evaluated_depsgraph_get()
    evaluated = model.evaluated_get(depsgraph)
    mesh = evaluated.to_mesh(preserve_all_data_layers=True, depsgraph=depsgraph)
    try:
        yield evaluated, mesh
    finally:
        evaluated.to_mesh_clear()


class MeshTriangles:
    def __init__(
        self,
        evaluated,
        mesh,
        *,
        position: Callable[[Vector], list[float]] = _vector_list,
        direction: Callable[[Vector], list[float]] = _vector_list,
        reverse_winding: bool = False,
    ):
        self.mesh = mesh
        self.position = position
        self.direction = direction
        self.transform = evaluated.matrix_world
        self.linear = self.transform.to_3x3()
        determinant = self.linear.determinant()
        if not math.isfinite(determinant) or determinant == 0:
            raise ValueError(f"{evaluated.name} has a singular or nonfinite world transform.")
        self.mirrored = determinant < 0
        self.reverse_winding = self.mirrored != reverse_winding
        self.normal_matrix = self.linear.inverted().transposed()
        self.positions = [self.transform @ vertex.co for vertex in mesh.vertices]
        if any(not finite(position) for position in self.positions):
            raise ValueError(f"{evaluated.name} has nonfinite mesh positions.")
        # Read authored properties from the original IDs in the evaluated slots.
        self.materials = [slot.material.original if slot.material else None for slot in evaluated.material_slots]
        self.vertices = []
        self.vertex_ids = {}

    def __iter__(self):
        self.mesh.calc_loop_triangles()
        for triangle in self.mesh.loop_triangles:
            polygon = self.mesh.polygons[triangle.polygon_index]
            loops = list(triangle.loops)
            if self.reverse_winding:
                loops[1], loops[2] = loops[2], loops[1]
            a, b, c = (self.positions[self.mesh.loops[loop].vertex_index] for loop in loops)
            area = (b - a).cross(c - a).length_squared
            if not math.isfinite(area) or area == 0:
                raise ValueError(f"{self.mesh.name}: polygon {polygon.index} contains a degenerate triangle.")
            yield polygon, loops

    def polygon_sample(self, polygon):
        corners = [self.positions[vertex] for vertex in polygon.vertices]
        normal = (corners[1] - corners[0]).cross(corners[2] - corners[0])
        # An n-gon can start with three collinear corners.
        if normal.length_squared == 0:
            return None
        if self.mirrored:
            normal.negate()
        reference = self.normal_matrix @ polygon.normal
        if normal.dot(reference) <= 0:
            normal = reference
        center = sum(corners, Vector((0, 0, 0))) / len(corners)
        return self.position(center), self.direction(unit(normal, f"Polygon {polygon.index}"))

    def corner_index(self, loop, normal=None, attributes=()):
        vertex = self.mesh.loops[loop].vertex_index
        if normal is None:
            normal = self.direction(unit(self.normal_matrix @ self.mesh.corner_normals[loop].vector, f"Loop {loop}"))
        key = (vertex, tuple(normal), attributes)
        if key not in self.vertex_ids:
            self.vertex_ids[key] = len(self.vertices)
            self.vertices.append((self.position(self.positions[vertex]), normal, attributes))
        return self.vertex_ids[key]
