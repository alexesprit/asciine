"""Export one Ocean Drive mesh from Blender's evaluated scene."""

import math
from pathlib import Path
import subprocess
from typing import Any

import bpy
from mathutils import Vector

from Tools.blender.assets import format_json
from Tools.blender.mesh import MeshTriangles, evaluated_mesh, finite, unit

LAMP_GROUPS = {
    "street-neon": 0,
    "headlight-positive-z": 1,
    "headlight-negative-z": 2,
    "taillight-positive-z": 3,
    "taillight-negative-z": 4,
    "canopy": 5,
}


def asciine_vector(vector):
    x, y, z = vector
    return [x, z, -y if y else 0.0]


def material_record(material):
    finish = material.get("asciine_finish") if material else None
    if type(finish) is not int or not 2 <= finish <= 11:
        raise ValueError("Each material needs a valid asciine_finish.")
    entry: dict[str, Any] = {"finish": finish}
    if not material.get("asciine_body_paint"):
        nodes = material.node_tree.nodes if material.node_tree else ()
        shader = next((node for node in nodes if node.type == "BSDF_PRINCIPLED"), None)
        if shader is None:
            raise ValueError(f"{material.name} needs a Principled BSDF Base Color.")
        color = shader.inputs["Base Color"]
        if color.is_linked:
            raise ValueError(f"{material.name} has a linked Base Color. Use a constant color.")
        entry["pigment"] = list(color.default_value[:3])
    if role := material.get("asciine_role"):
        if not isinstance(role, str):
            raise ValueError(f"{material.name}: asciine_role must be a string.")
        entry["role"] = role
    if (tower := material.get("asciine_window_tower")) is not None:
        if type(tower) is not int or tower < 0:
            raise ValueError(f"{material.name}: asciine_window_tower must be a nonnegative integer.")
        entry["windowTower"] = tower
    return entry


def required_vector(owner, key):
    values = owner.get(key)
    if values is None or len(values) != 3 or not finite(values):
        raise ValueError(f"{owner.name} needs a three-component {key}.")
    return Vector(values)


def required_number(owner, key):
    value = owner.get(key)
    if type(value) not in (float, int) or not math.isfinite(value):
        raise ValueError(f"{owner.name} needs a finite {key}.")
    return value


def material_metadata(material, kind):
    lamp = material.get("asciine_lamp")
    if lamp is not None and lamp not in LAMP_GROUPS:
        raise ValueError(f"{material.name}: unknown asciine_lamp {lamp}.")
    part = material.get("asciine_part")
    if part is not None and (kind != "palm" or type(part) is not int or part < 0):
        raise ValueError(f"{material.name}: invalid palm part ID.")
    return LAMP_GROUPS[lamp] if isinstance(lamp, str) else None, part


def palm_metadata(model, materials, transform, linear):
    upper = model.get("asciine_upper_trunk")
    if type(upper) is not int or upper < 0:
        raise ValueError(f"{model.name} needs an integer asciine_upper_trunk part ID.")
    fronds = {}
    for material in materials:
        part = material.get("asciine_part")
        if part is None or part == upper:
            continue
        axis = unit(linear @ required_vector(material, "asciine_frond_axis"), material.name)
        record = {
            "part": part,
            "axis": asciine_vector(axis),
            "phase": required_number(material, "asciine_frond_phase"),
        }
        if part in fronds and fronds[part] != record:
            raise ValueError(f"Conflicting frond parameters for part {part}.")
        fronds[part] = record
    return {
        "hinge": asciine_vector(transform @ required_vector(model, "asciine_hinge")),
        "crown": asciine_vector(transform @ required_vector(model, "asciine_crown")),
        "upperTrunk": upper,
        "phase": 0,
        "fronds": [fronds[key] for key in sorted(fronds)],
    }


def geometry(model, evaluated, mesh, kind):
    mesh_geometry = MeshTriangles(evaluated, mesh, position=asciine_vector, direction=asciine_vector)
    materials = mesh_geometry.materials
    records = [material_record(material) for material in materials]
    semantics = [material_metadata(material, kind) for material in materials]
    use_surfaces = model.get("asciine_flat_samples", False)
    triangles, surfaces = [], []
    surface_ids = {}
    for polygon, loops in mesh_geometry:
        slot = polygon.material_index
        if slot >= len(records):
            raise ValueError(f"Polygon {polygon.index} has no assigned material.")
        lamp, part = semantics[slot]

        surface_id = None
        flat_normal = None
        if use_surfaces and not polygon.use_smooth and not mesh.has_custom_normals:
            if polygon.index not in surface_ids:
                sample = mesh_geometry.polygon_sample(polygon)
                if sample is not None:
                    center, normal = sample
                    surface_ids[polygon.index] = len(surfaces)
                    surfaces.append({"center": center, "normal": normal})
            surface_id = surface_ids.get(polygon.index)
            if surface_id is not None:
                flat_normal = surfaces[surface_id]["normal"]

        attributes = (("deformationPart", part),) if part is not None else ()
        indices = [mesh_geometry.corner_index(loop, flat_normal, attributes) for loop in loops]
        primitive = {"indices": indices, "material": slot}
        if surface_id is not None:
            primitive["surface"] = surface_id
        if lamp is not None:
            primitive["lamp"] = lamp
        triangles.append(primitive)

    if not triangles:
        raise ValueError(f"{model.name} has no triangles after evaluation.")
    result = {
        "version": 1,
        "kind": kind,
        "vertices": [
            {"position": position, "normal": normal, **dict(attributes)}
            for position, normal, attributes in mesh_geometry.vertices
        ],
        "triangles": triangles,
        "materials": records,
        "surfaces": surfaces,
    }
    if kind == "vehicle":
        result["vehicle"] = {key: required_number(model, f"asciine_{key}") for key in ("front", "rear", "wheelbase")}
    elif kind == "palm":
        result["palm"] = palm_metadata(model, materials, mesh_geometry.transform, mesh_geometry.linear)
    return result


def encode(source):
    model = bpy.context.scene.objects.get(source.stem)
    if model is None:
        meshes = [obj for obj in bpy.context.scene.objects if obj.type == "MESH"]
        if len(meshes) != 1:
            raise ValueError(f"Name the asset mesh {source.stem} or keep a single mesh object in the scene.")
        model = meshes[0]
    if model.type != "MESH":
        raise ValueError(f"{model.name} must be a mesh.")
    kind = model.get("asciine_kind", "street")
    if kind not in ("street", "vehicle", "palm"):
        raise ValueError(f"{model.name} has an unknown asciine_kind.")
    with evaluated_mesh(model) as (evaluated, mesh):
        document = geometry(model, evaluated, mesh, kind)

    return format_json(document)


def validate(candidate, asset_id):
    validator = Path(__file__).resolve().parents[3] / "build/asciine-render"
    if not validator.is_file():
        raise ValueError(f"Missing runtime validator {validator}. Run make build/asciine-render.")
    command = [str(validator), "validate-ocean-asset", str(candidate)]
    if asset_id is not None:
        command += ["--bundled", asset_id]
    result = subprocess.run(command, text=True, capture_output=True)
    if result.returncode:
        raise ValueError(result.stderr.strip() or f"Runtime validation failed for {candidate}.")
