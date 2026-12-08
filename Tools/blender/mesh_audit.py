"""Read-only audit of one evaluated Ocean Drive mesh and its production export."""

import argparse
from collections import defaultdict
from itertools import combinations
import json
import math
from pathlib import Path
import sys
from tempfile import TemporaryDirectory

import bmesh
import bpy
from mathutils import Vector
from mathutils.bvhtree import BVHTree

sys.path.insert(0, str(Path(__file__).resolve().parents[2]))
from Tools.blender.assets import export_loaded
from Tools.blender.mesh import evaluated_mesh
from Tools.blender.scenes import SCENES


def check_triangles(mesh, materials, document, inspect):
    vertices = document["vertices"]
    worst = defaultdict(float)
    thin = []
    mesh.calc_loop_triangles()
    for triangle, row in zip(mesh.loop_triangles, document["triangles"], strict=True):
        a, b, c = [Vector(vertices[i]["position"]) for i in row["indices"]]
        normal = (b - a).cross(c - a)
        assert isinstance(normal, Vector)
        if inspect:
            longest_sq = max((b - a).length_squared, (c - b).length_squared, (a - c).length_squared)
            if normal.length / longest_sq < 0.01:
                thin.append(triangle.index)
        face = mesh.polygons[triangle.polygon_index]
        if face.use_smooth or mesh.has_custom_normals:
            continue
        shading = Vector(vertices[row["indices"][0]]["normal"])
        angle = math.degrees(normal.angle(shading))
        if angle > 30:
            worst[face.index] = max(worst[face.index], angle)
    if inspect:
        print(f"Inspect: triangles with altitude below 1% of longest edge: {thin}")
    return [
        f"Face {i} ({materials[mesh.polygons[i].material_index].name}): "
        f"exported flat normal is {angle:.1f}° from its triangle."
        for i, angle in worst.items()
    ]


def components(bm):
    pending = set(bm.faces)
    groups = []
    while pending:
        stack = [pending.pop()]
        faces = []
        while stack:
            face = stack.pop()
            faces.append(face)
            for edge in face.edges:
                for other in edge.link_faces:
                    if other in pending:
                        pending.remove(other)
                        stack.append(other)
        groups.append(faces)
    return sorted(groups, key=lambda faces: min(f.index for f in faces))


def component_tree(points, faces):
    return BVHTree.FromPolygons(points, [[v.index for v in f.verts] for f in faces])


def inside(tree, point, direction, epsilon):
    # Odd/even intersections also work for an inward-wound or reflected shell.
    count = 0
    while True:
        hit, _, _, _ = tree.ray_cast(point, direction)
        if hit is None:
            return count % 2 == 1
        count += 1
        advanced = hit + direction * epsilon
        if (advanced - point).dot(direction) <= 0:
            return None
        point = advanced


def check_components(mesh, materials, transform, kind, inspect):
    bm = bmesh.new()
    try:
        bm.from_mesh(mesh)
        groups = components(bm)
        points = [transform @ v.co for v in mesh.vertices]
        bodies, mounts, trees = [], [], []
        for faces in groups:
            edges = {edge for f in faces for edge in f.edges}
            boundary = [e for e in edges if e.is_boundary]
            first = min(f.index for f in faces)
            mats = {materials[f.material_index] for f in faces}
            if inspect:
                print(f"Inspect: component at face {first}: {len(faces)} faces, {len(boundary)} boundary edges")
                trees.append((first, component_tree(points, faces)))
            if kind != "vehicle":
                continue
            painted = any(mat.get("asciine_body_paint") for mat in mats)
            glazed = any(mat.get("asciine_finish") == 4 for mat in mats)
            if painted and glazed and all(e.is_manifold and e.is_contiguous for e in edges):
                bodies.append(component_tree(points, faces))
            mirror = any("mirror" in mat.name.lower() and "glass" in mat.name.lower() for mat in mats)
            if painted and mirror and boundary:
                mounts.append((first, boundary))
        if inspect:
            for (a, left), (b, right) in combinations(trees, 2):
                if left.overlap(right):
                    print(f"Inspect: components at faces {a} and {b} touch or intersect")
        findings = []
        if mounts and len(bodies) != 1:
            print("Mirror exposure untested: could not identify one closed painted and glazed body.")
        elif mounts:
            tree = bodies[0]
            directions = [Vector(d).normalized() for d in ((1, 0.31, 0.17), (-0.21, 1, 0.43), (0.37, -0.13, 1))]
            for first, boundary in mounts:
                samples = [points[v.index] for v in {v for e in boundary for v in e.verts}]
                samples.extend((points[e.verts[0].index] + points[e.verts[1].index]) * 0.5 for e in boundary)
                buried = False
                outside = []
                for p in samples:
                    distance = tree.find_nearest(p)[3]
                    if distance < 0.0001:
                        continue
                    votes = [inside(tree, p, d, 0.00001) for d in directions]
                    if all(votes):
                        buried = True
                    elif all(vote is False for vote in votes):
                        outside.append(distance)
                if buried and outside:
                    findings.append(
                        f"Mirror component at face {first}: open attachment crosses the body; "
                        f"exposed boundary reaches {1000 * max(outside):.1f} mm outside."
                    )
        return findings
    finally:
        bm.free()


def main():
    parser = argparse.ArgumentParser(prog="asciine mesh-audit", description=__doc__)
    parser.add_argument("source", type=Path)
    parser.add_argument(
        "--inspect",
        action="store_true",
        help="List thin triangles, boundaries and component intersections.",
    )
    args = parser.parse_args(sys.argv[sys.argv.index("--") + 1 :])
    source = args.source.resolve()
    if source.suffix.lower() != ".blend" or not source.is_file():
        parser.error(f"Expected an existing .blend file: {source}")
    bpy.ops.wm.open_mainfile(filepath=str(source), load_ui=False, use_scripts=False)
    with TemporaryDirectory() as folder:
        path = export_loaded(SCENES["ocean-drive"], source, Path(folder) / "audit.json")
        document = json.loads(path.read_bytes())
    # export_loaded already validated the named object or the single-mesh fallback.
    model = bpy.context.scene.objects.get(source.stem)
    if model is None:
        model = next(o for o in bpy.context.scene.objects if o.type == "MESH")
    with evaluated_mesh(model) as (evaluated, mesh):
        print(
            f"{source.name} / {model.name}: export valid, {len(document['triangles'])} triangles, "
            f"{len(mesh.vertices)} evaluated vertices, {len(document['vertices'])} exported vertices"
        )
        materials = [slot.material for slot in evaluated.material_slots]
        findings = check_triangles(mesh, materials, document, args.inspect)
        findings += check_components(mesh, materials, evaluated.matrix_world, document["kind"], args.inspect)
    print(f"Review findings: {len(findings)}")
    for finding in findings:
        print(f"  {finding}")


if __name__ == "__main__":
    main()
