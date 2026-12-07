"""Bake collision-only triangles from the exterior GLB with Blender in background mode.

Run with blender -b --factory-startup --python-exit-code 1 --python tools/authoring/bake_exterior_fittings.py
then run bake_exterior_fittings.gd with the project's Godot executable.
"""
import json
import math
from pathlib import Path
import struct

import bmesh
import bpy
import numpy as np

ROOT = Path(__file__).resolve().parents[2]
SOURCE = ROOT / "assets/models/architecture/arctic_base_rebuild/arctic_base_rebuild.glb"
OUTPUT = ROOT / "tools/.local/exterior_fitting_faces.bin"

PARTS = (
    "Antenna_CentralLattice",
    "Antenna_ScienceMast",
    "Antenna_Footings",
    "Fitted_Entrance_Reveals",
    "Entrance_Weather_Hood",
    "West_Entrance_Fixtures",
    "West_Entrance_Identification",
    "Ribs_Flashings_and_Bays",
    "Roof_Wall_Folded_Flashing",
    "Perimeter_Pipe_Anchors",
    "Facade_Service_Fittings",
    "Facade_Mounting_Hardware",
)
TYPES = {5121: "u1", 5123: "<u2", 5125: "<u4", 5126: "<f4"}


def triangles(doc, blob, node, primitive):
    def accessor(number, width):
        spec = doc["accessors"][number]
        view = doc["bufferViews"][spec["bufferView"]]
        dtype = np.dtype(TYPES[spec["componentType"]])
        offset = view.get("byteOffset", 0) + spec.get("byteOffset", 0)
        stride = view.get("byteStride", width * dtype.itemsize)
        return np.ndarray((spec["count"], width), dtype, blob, offset, (stride, dtype.itemsize))

    assert "rotation" not in node and "matrix" not in node, node["name"]
    vertices = accessor(primitive["attributes"]["POSITION"], 3)
    vertices = vertices * node.get("scale", (1, 1, 1)) + node.get("translation", (0, 0, 0))
    # Blender's triangle winding differs from Godot's. Reverse it on export.
    indices = accessor(primitive["indices"], 1).reshape(-1, 3)
    positions, remap = np.unique(vertices.round(5), axis=0, return_inverse=True)
    return positions, remap[indices]


def bake_piece(vertices, triangles, angle, ratio):
    mesh = bpy.data.meshes.new("Fitting collision")
    mesh.from_pydata(vertices.tolist(), [], triangles.tolist())
    mesh.validate()
    geometry = bmesh.new()
    geometry.from_mesh(mesh)
    geometry.normal_update()
    bmesh.ops.dissolve_limit(
        geometry, angle_limit=angle, use_dissolve_boundaries=False,
        verts=list(geometry.verts), edges=list(geometry.edges),
    )
    bmesh.ops.triangulate(geometry, faces=list(geometry.faces))
    geometry.to_mesh(mesh)
    geometry.free()
    reduced = None
    obj = None
    if ratio < 1 and len(mesh.polygons) >= 120:
        obj = bpy.data.objects.new("Collision reduction", mesh)
        bpy.context.scene.collection.objects.link(obj)
        modifier = obj.modifiers.new("Simplify bevels", "DECIMATE")
        modifier.ratio = ratio
        reduced = obj.evaluated_get(bpy.context.evaluated_depsgraph_get())
    result = reduced.to_mesh() if reduced else mesh
    result.calc_loop_triangles()
    faces = []
    for tri in result.loop_triangles:
        for index in reversed(tri.vertices):
            faces.extend(result.vertices[index].co)
    if reduced:
        reduced.to_mesh_clear()
        bpy.data.objects.remove(obj, do_unlink=True)
    bpy.data.meshes.remove(mesh)
    return np.array(faces, dtype="<f4")


with SOURCE.open("rb") as file:
    file.seek(12)
    json_size, tag = struct.unpack("<I4s", file.read(8))
    assert tag == b"JSON"
    doc = json.loads(file.read(json_size))
    bin_size, tag = struct.unpack("<I4s", file.read(8))
    assert tag == b"BIN\0"
    blob = file.read(bin_size)

results = []
for node in doc["nodes"]:
    name = node.get("name", "")
    if name not in PARTS and not name.startswith("Custom_"):
        continue
    pieces = []
    for primitive in doc["meshes"][node["mesh"]]["primitives"]:
        material = doc["materials"][primitive["material"]]["name"]
        if name == "West_Entrance_Identification" and ("white marking" in material or "oxide identification" in material):
            continue
        vertices, indices = triangles(doc, blob, node, primitive)
        angle = math.radians(3 if name in ("Fitted_Entrance_Reveals", "Entrance_Weather_Hood") else 12)
        ratio = 1.0
        if name == "Ribs_Flashings_and_Bays":
            ratio = 0.20 if len(indices) > 10000 else 0.60
        elif name.startswith("Antenna_") or name in ("Perimeter_Pipe_Anchors", "Facade_Mounting_Hardware"):
            ratio = 0.30
        pieces.append(bake_piece(vertices, indices, angle, ratio))
    result = np.concatenate(pieces)
    print(f"{name}: {result.size // 9:,} collision triangles")
    results.append(result)
assert results

OUTPUT.parent.mkdir(parents=True, exist_ok=True)
np.concatenate(results).tofile(OUTPUT)
