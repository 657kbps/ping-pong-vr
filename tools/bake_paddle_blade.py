"""Bake the paddle's three blade wood materials to glTF textures.

The blade is a five-ply wood sandwich.  The Blender source materials use
procedural Generated-coordinate Noise shaders, which glTF cannot represent;
the game asset therefore carries only flat base colours for the three blade
layers.  This script bakes each layer's base colour and tangent-space normal
onto the existing GLB primitives without changing their topology, transforms,
material order, or the other five surfaces.

Run with the source paddle blend:
  blender --background SOURCE.blend --python tools/bake_paddle_blade.py -- \
    --input assets/models/table_tennis_paddle.glb \
    --output .tools/paddle-export/table_tennis_paddle-blade.glb \
    --size 512

The blade has no authored UVs.  Each primitive is welded by position, given a
temporary Smart UV Project layout, and baked from a copy of its Blender
material.  A full-blade bounding box is injected as loose vertices so the
Generated texture coordinates match the original blade object rather than the
narrow bounding box of one layer primitive.  The resulting UVs and embedded
PNG textures are written back into the GLB.
"""

import argparse
import copy
import json
import math
import struct
import sys
from pathlib import Path

import bpy


COMPONENTS = {5121: ("B", 1), 5123: ("H", 2), 5125: ("I", 4), 5126: ("f", 4)}
WIDTHS = {"SCALAR": 1, "VEC2": 2, "VEC3": 3, "VEC4": 4}
BLADE_MATERIALS = ["Blade_Limba_Outer", "Blade_Wenge_Layer", "Blade_Ayous_Core"]


def read_glb(path):
    data = path.read_bytes()
    magic, version, length = struct.unpack_from("<III", data)
    if magic != 0x46546C67 or version != 2 or length != len(data):
        raise ValueError("Expected a complete glTF 2.0 binary")
    document = None
    binary = None
    offset = 12
    while offset < length:
        size, kind = struct.unpack_from("<II", data, offset)
        payload = data[offset + 8:offset + 8 + size]
        if kind == 0x4E4F534A:
            document = json.loads(payload)
        elif kind == 0x004E4942:
            binary = payload
        offset += 8 + size
    if document is None or binary is None or len(document["buffers"]) != 1:
        raise ValueError("Expected one embedded GLB buffer")
    return document, bytearray(binary)


def read_accessor(document, binary, index):
    accessor = document["accessors"][index]
    view = document["bufferViews"][accessor["bufferView"]]
    code, component_size = COMPONENTS[accessor["componentType"]]
    width = WIDTHS[accessor["type"]]
    stride = view.get("byteStride", component_size * width)
    start = view.get("byteOffset", 0) + accessor.get("byteOffset", 0)
    return [struct.unpack_from("<" + code * width, binary, start + i * stride)
            for i in range(accessor["count"])]


def append_view(document, binary, payload, target=None):
    binary.extend(b"\0" * (-len(binary) % 4))
    view = {"buffer": 0, "byteOffset": len(binary), "byteLength": len(payload)}
    if target is not None:
        view["target"] = target
    index = len(document["bufferViews"])
    document["bufferViews"].append(view)
    binary.extend(payload)
    return index


def append_accessor(document, binary, values, kind, component_type, target):
    width = WIDTHS[kind]
    code, _ = COMPONENTS[component_type]
    payload = struct.pack("<" + code * (len(values) * width),
                          *(component for row in values for component in row))
    accessor = {"bufferView": append_view(document, binary, payload, target),
                "componentType": component_type, "count": len(values), "type": kind}
    if kind == "VEC3":
        accessor["min"] = [min(row[i] for row in values) for i in range(3)]
        accessor["max"] = [max(row[i] for row in values) for i in range(3)]
    index = len(document["accessors"])
    document["accessors"].append(accessor)
    return index


def append_texture(document, binary, path, name, sampler):
    image_index = len(document.setdefault("images", []))
    document["images"].append({"name": name, "mimeType": "image/png",
                                "bufferView": append_view(document, binary, path.read_bytes())})
    texture_index = len(document.setdefault("textures", []))
    document["textures"].append({"sampler": sampler, "source": image_index, "name": name})
    return texture_index


def save_glb(path, document, binary):
    document["buffers"][0]["byteLength"] = len(binary)
    encoded = json.dumps(document, separators=(",", ":"), ensure_ascii=False).encode("utf-8")
    encoded += b" " * (-len(encoded) % 4)
    binary.extend(b"\0" * (-len(binary) % 4))
    length = 12 + 8 + len(encoded) + 8 + len(binary)
    path.write_bytes(struct.pack("<III", 0x46546C67, 2, length)
                     + struct.pack("<II", len(encoded), 0x4E4F534A) + encoded
                     + struct.pack("<II", len(binary), 0x004E4942) + binary)


def bake_map(scene, material, image_node, output, size, kind, prefix):
    image = bpy.data.images.new(prefix + "_" + kind, width=size, height=size, alpha=False)
    image.colorspace_settings.name = "sRGB" if kind == "albedo" else "Non-Color"
    image_node.image = image
    material.node_tree.nodes.active = image_node
    image_node.select = True
    if kind == "albedo":
        bpy.ops.object.bake(type="DIFFUSE", pass_filter={"COLOR"}, margin=16,
                            use_clear=True, use_selected_to_active=False)
    else:
        bpy.ops.object.bake(type="NORMAL", normal_space="TANGENT", margin=16,
                            use_clear=True, use_selected_to_active=False,
                            normal_r="POS_X", normal_g="POS_Y", normal_b="POS_Z")
    image.filepath_raw = str(output)
    image.file_format = "PNG"
    image.save()
    print("BLADE BAKE", material.name, kind, output, flush=True)


def bounds_for_blade(document):
    mins = [1e30, 1e30, 1e30]
    maxs = [-1e30, -1e30, -1e30]
    for primitive in document["meshes"][0]["primitives"]:
        material_name = document["materials"][primitive["material"]]["name"]
        if material_name not in BLADE_MATERIALS:
            continue
        accessor = document["accessors"][primitive["attributes"]["POSITION"]]
        for i in range(3):
            mins[i] = min(mins[i], accessor["min"][i])
            maxs[i] = max(maxs[i], accessor["max"][i])
    return tuple(mins), tuple(maxs)


def bake_primitive(document, binary, primitive, source_material_name, output_dir, size,
                    blade_min, blade_max, sampler):
    positions = read_accessor(document, binary, primitive["attributes"]["POSITION"])
    normals = read_accessor(document, binary, primitive["attributes"]["NORMAL"])
    indices = [row[0] for row in read_accessor(document, binary, primitive["indices"])]
    triangles = [indices[i:i + 3] for i in range(0, len(indices), 3)]

    # glTF splits vertices at normal seams.  Weld by position before UV unwrap
    # so each narrow wood strip becomes a coherent island.
    welded_positions = []
    weld_map = {}
    original_vertex_for_weld = []
    welded_triangles = []
    for triangle in triangles:
        welded_triangle = []
        for original_index in triangle:
            point = positions[original_index]
            key = (round(point[0], 6), round(point[1], 6), round(point[2], 6))
            welded_index = weld_map.get(key)
            if welded_index is None:
                welded_index = len(welded_positions)
                weld_map[key] = welded_index
                welded_positions.append(point)
                original_vertex_for_weld.append(original_index)
            welded_triangle.append(welded_index)
        welded_triangles.append(welded_triangle)

    # Generated coordinates use the object's whole bounding box.  The Wenge
    # and Ayous primitives only contain the side strips, so add the source
    # blade's full box as loose vertices; otherwise their generated grain is
    # stretched by the layer's narrow Z extent.
    corners = [
        (blade_min[0], blade_min[1], blade_min[2]),
        (blade_min[0], blade_min[1], blade_max[2]),
        (blade_min[0], blade_max[1], blade_min[2]),
        (blade_min[0], blade_max[1], blade_max[2]),
        (blade_max[0], blade_min[1], blade_min[2]),
        (blade_max[0], blade_min[1], blade_max[2]),
        (blade_max[0], blade_max[1], blade_min[2]),
        (blade_max[0], blade_max[1], blade_max[2]),
    ]
    all_positions = welded_positions + corners

    source_material = bpy.data.materials[source_material_name].copy()
    source_material.name = "Godot_Blade_Bake_" + source_material_name
    principled = next(n for n in source_material.node_tree.nodes if n.type == "BSDF_PRINCIPLED")
    roughness = principled.inputs["Roughness"].default_value

    for obj in bpy.context.scene.objects:
        obj.hide_render = True
    if bpy.context.object and bpy.context.object.mode != "OBJECT":
        bpy.ops.object.mode_set(mode="OBJECT")
    bpy.ops.object.select_all(action="DESELECT")

    mesh = bpy.data.meshes.new("Godot_Blade_UV_" + source_material_name)
    mesh.from_pydata(all_positions, [], welded_triangles)
    mesh.validate(verbose=False, clean_customdata=False)
    mesh.update()
    for polygon in mesh.polygons:
        polygon.use_smooth = True
        polygon.material_index = 0
    mesh.set_sharp_from_angle(angle=math.radians(35))
    mesh.update()

    obj = bpy.data.objects.new("Godot_Blade_Bake_" + source_material_name, mesh)
    bpy.context.scene.collection.objects.link(obj)
    obj.data.materials.append(source_material)
    obj.select_set(True)
    bpy.context.view_layer.objects.active = obj
    bpy.ops.object.mode_set(mode="EDIT")
    bpy.ops.mesh.select_all(action="SELECT")
    bpy.ops.uv.smart_project(angle_limit=math.radians(66), island_margin=0.035,
                             margin_method="FRACTION", rotate_method="AXIS_ALIGNED_Y")
    bpy.ops.object.mode_set(mode="OBJECT")
    uv = mesh.uv_layers.active
    if uv is None:
        raise ValueError("Blade UV unwrap failed for " + source_material_name)

    scene = bpy.context.scene
    scene.render.engine = "CYCLES"
    scene.cycles.device = "CPU"
    scene.cycles.samples = 16
    scene.render.bake.use_selected_to_active = False
    image_node = source_material.node_tree.nodes.new("ShaderNodeTexImage")
    image_node.name = "Godot_Bake_Target"
    output_dir.mkdir(parents=True, exist_ok=True)
    slug = source_material_name.removeprefix("Blade_").lower().replace("_", "-")
    albedo_path = output_dir / ("blade-%s-albedo.png" % slug)
    normal_path = output_dir / ("blade-%s-normal.png" % slug)
    bake_map(scene, source_material, image_node, albedo_path, size, "albedo", source_material_name)
    bake_map(scene, source_material, image_node, normal_path, size, "normal", source_material_name)

    baked_positions, baked_normals, baked_uvs, baked_indices = [], [], [], []
    vertices = {}
    for polygon in mesh.polygons:
        for loop_index in polygon.loop_indices:
            welded_index = mesh.loops[loop_index].vertex_index
            if welded_index >= len(welded_positions):
                continue
            original_index = original_vertex_for_weld[welded_index]
            coordinate = tuple(uv.data[loop_index].uv)
            key = (original_index, coordinate)
            if key not in vertices:
                vertices[key] = len(baked_positions)
                baked_positions.append(positions[original_index])
                baked_normals.append(normals[original_index])
                # glTF texture V is opposite Blender's UV V.
                baked_uvs.append((coordinate[0], 1.0 - coordinate[1]))
            baked_indices.append((vertices[key],))

    primitive["attributes"] = {
        "POSITION": append_accessor(document, binary, baked_positions, "VEC3", 5126, 34962),
        "NORMAL": append_accessor(document, binary, baked_normals, "VEC3", 5126, 34962),
        "TEXCOORD_0": append_accessor(document, binary, baked_uvs, "VEC2", 5126, 34962),
    }
    primitive["indices"] = append_accessor(document, binary, baked_indices, "SCALAR", 5125, 34963)
    albedo = append_texture(document, binary, albedo_path,
                            source_material_name + "_Albedo", sampler)
    normal = append_texture(document, binary, normal_path,
                            source_material_name + "_Normal", sampler)
    gltf_material = document["materials"][primitive["material"]]
    pbr = gltf_material.setdefault("pbrMetallicRoughness", {})
    pbr["baseColorFactor"] = [1, 1, 1, 1]
    pbr["baseColorTexture"] = {"index": albedo, "texCoord": 0}
    pbr["roughnessFactor"] = float(roughness)
    gltf_material["normalTexture"] = {"index": normal, "texCoord": 0, "scale": 1.0}
    gltf_material["extras"] = {
        "source_material": source_material_name,
        "baked_from": Path(bpy.data.filepath).name,
        "bake_resolution": size,
    }
    bpy.data.objects.remove(obj, do_unlink=True)
    bpy.data.meshes.remove(mesh, do_unlink=True)
    return len(baked_positions), len(triangles)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--input", type=Path, required=True)
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--size", type=int, default=512)
    parser.add_argument("--materials", nargs="+", default=BLADE_MATERIALS)
    arg_start = sys.argv.index("--") + 1
    args = parser.parse_args(sys.argv[arg_start:])
    source_path = args.input.resolve()
    output_path = args.output.resolve()
    if source_path == output_path:
        raise ValueError("Use a separate output path; review before replacing the game asset")
    document, binary = read_glb(source_path)
    original = copy.deepcopy(document)
    blade_min, blade_max = bounds_for_blade(document)
    sampler = len(document.setdefault("samplers", []))
    document["samplers"].append({"magFilter": 9729, "minFilter": 9987,
                                  "wrapS": 33071, "wrapT": 33071})
    targets = []
    for material_name in args.materials:
        material_index = next((i for i, material in enumerate(document["materials"])
                               if material["name"] == material_name), None)
        if material_index is None:
            raise ValueError("Missing GLB material: " + material_name)
        primitives = [(mesh_index, primitive_index, primitive)
                      for mesh_index, mesh in enumerate(document["meshes"])
                      for primitive_index, primitive in enumerate(mesh["primitives"])
                      if primitive.get("material") == material_index]
        if len(primitives) != 1:
            raise ValueError("Expected exactly one primitive for " + material_name)
        targets.append((material_name, material_index, primitives[0]))

    results = []
    for material_name, material_index, (_, _, primitive) in targets:
        result = bake_primitive(document, binary, primitive, material_name,
                                output_path.parent, args.size, blade_min, blade_max, sampler)
        results.append({"material": material_name, "vertices": result[0], "triangles": result[1]})

    # Keep material and surface order exact; only the requested blade
    # primitives may change.  All other geometry, node transforms and the
    # existing handle textures stay byte-for-byte equivalent in content.
    assert [material["name"] for material in original["materials"]] == \
            [material["name"] for material in document["materials"]]
    changed = {material_index for _, material_index, _ in targets}
    for source_mesh, baked_mesh in zip(original["meshes"], document["meshes"]):
        assert len(source_mesh["primitives"]) == len(baked_mesh["primitives"])
        for old, new in zip(source_mesh["primitives"], baked_mesh["primitives"]):
            if old.get("material") not in changed:
                assert old == new
    for node in document["nodes"]:
        if "material_set" in node.get("extras", {}):
            node["extras"]["material_set"] = "PBR; blade and handle wood baked to textures"
    save_glb(output_path, document, binary)
    print("BLADE BAKE COMPLETE", json.dumps({
        "output": str(output_path), "size_bytes": output_path.stat().st_size,
        "materials": results, "source_blend": bpy.data.filepath}, ensure_ascii=False), flush=True)


if __name__ == "__main__":
    main()
