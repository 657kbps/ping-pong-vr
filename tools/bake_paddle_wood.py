"""Bake the original Blender walnut shader onto the existing game handle.

Run with Blender, keeping the source blend and seven other GLB surfaces intact:
  blender --background SOURCE.blend --python tools/bake_paddle_wood.py -- \
    --input assets/models/table_tennis_paddle.glb \
    --output .tools/paddle-wood/table_tennis_paddle-textured.glb

The original material uses Generated coordinates, Noise and Bump nodes, which
are not portable glTF shaders. Bake its unlit base colour and tangent-space
normal to 1024px images. Only the handle primitive gains UVs and textures; all
other primitives, node transforms, markers and material indices are preserved.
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


def bake_map(scene, material, image_node, output, size, kind):
    image = bpy.data.images.new("Walnut_" + kind, width=size, height=size, alpha=False)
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
    print("WOOD BAKE", kind, output, flush=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--input", type=Path, required=True)
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--size", type=int, default=1024)
    args = parser.parse_args(sys.argv[sys.argv.index("--") + 1:])
    source_path = args.input.resolve()
    output_path = args.output.resolve()
    if source_path == output_path:
        raise ValueError("Use a separate output path; review before replacing the game asset")
    document, binary = read_glb(source_path)
    original = copy.deepcopy(document)
    handle_index = next(i for i, m in enumerate(document["materials"])
                        if m["name"] == "Handle_Wood")
    handle_primitives = [(m, p) for m in document["meshes"] for p in m["primitives"]
                         if p.get("material") == handle_index]
    if len(handle_primitives) != 1:
        raise ValueError("Expected exactly one handle primitive")
    _, primitive = handle_primitives[0]
    positions = read_accessor(document, binary, primitive["attributes"]["POSITION"])
    normals = read_accessor(document, binary, primitive["attributes"]["NORMAL"])
    indices = [row[0] for row in read_accessor(document, binary, primitive["indices"])]
    triangles = [indices[i:i + 3] for i in range(0, len(indices), 3)]

    # Read the real shader from the blend opened by this background process.
    # Original Generated coordinates are per-handle, not per complete paddle.
    material = bpy.data.materials["Handle_Walnut"].copy()
    material.name = "Godot_Walnut_Bake"
    principled = next(n for n in material.node_tree.nodes if n.type == "BSDF_PRINCIPLED")
    roughness = principled.inputs["Roughness"].default_value
    for obj in bpy.context.scene.objects:
        obj.hide_render = True
    if bpy.context.object and bpy.context.object.mode != "OBJECT":
        bpy.ops.object.mode_set(mode="OBJECT")
    bpy.ops.object.select_all(action="DESELECT")
    mesh = bpy.data.meshes.new("Godot_Handle_UV")
    mesh.from_pydata(positions, [], triangles)
    mesh.update()
    mesh.normals_split_custom_set_from_vertices(normals)
    for polygon in mesh.polygons:
        polygon.use_smooth = True
    handle = bpy.data.objects.new("Godot_Handle_Bake", mesh)
    bpy.context.scene.collection.objects.link(handle)
    handle.data.materials.append(material)
    handle.select_set(True)
    bpy.context.view_layer.objects.active = handle
    bpy.ops.object.mode_set(mode="EDIT")
    bpy.ops.mesh.select_all(action="SELECT")
    bpy.ops.uv.smart_project(angle_limit=math.radians(66), island_margin=0.035,
                             margin_method="FRACTION", rotate_method="AXIS_ALIGNED_Y")
    bpy.ops.object.mode_set(mode="OBJECT")
    uv = mesh.uv_layers.active
    if uv is None:
        raise ValueError("Handle UV unwrap failed")

    scene = bpy.context.scene
    scene.render.engine = "CYCLES"
    scene.cycles.device = "CPU"
    scene.cycles.samples = 16
    scene.render.bake.use_selected_to_active = False
    image_node = material.node_tree.nodes.new("ShaderNodeTexImage")
    image_node.name = "Godot_Bake_Target"
    output_path.parent.mkdir(parents=True, exist_ok=True)
    albedo_path = output_path.parent / "handle-walnut-albedo.png"
    normal_path = output_path.parent / "handle-walnut-normal.png"
    bake_map(scene, material, image_node, albedo_path, args.size, "albedo")
    bake_map(scene, material, image_node, normal_path, args.size, "normal")

    # Split only UV seam vertices; keep all original coordinates and normals.
    baked_positions, baked_normals, baked_uvs, baked_indices = [], [], [], []
    vertices = {}
    for polygon in mesh.polygons:
        for loop_index in polygon.loop_indices:
            vertex_index = mesh.loops[loop_index].vertex_index
            coordinate = tuple(uv.data[loop_index].uv)
            key = (vertex_index, coordinate)
            if key not in vertices:
                vertices[key] = len(baked_positions)
                baked_positions.append(positions[vertex_index])
                baked_normals.append(normals[vertex_index])
                # glTF's texture V direction is opposite Blender's UV V.
                baked_uvs.append((coordinate[0], 1.0 - coordinate[1]))
            baked_indices.append((vertices[key],))
    primitive["attributes"] = {
        "POSITION": append_accessor(document, binary, baked_positions, "VEC3", 5126, 34962),
        "NORMAL": append_accessor(document, binary, baked_normals, "VEC3", 5126, 34962),
        "TEXCOORD_0": append_accessor(document, binary, baked_uvs, "VEC2", 5126, 34962),
    }
    primitive["indices"] = append_accessor(document, binary, baked_indices, "SCALAR", 5125, 34963)
    sampler = len(document.setdefault("samplers", []))
    document["samplers"].append({"magFilter": 9729, "minFilter": 9987,
                                  "wrapS": 33071, "wrapT": 33071})
    albedo = append_texture(document, binary, albedo_path, "Handle_Walnut_Albedo", sampler)
    normal = append_texture(document, binary, normal_path, "Handle_Walnut_Normal", sampler)
    handle_material = document["materials"][handle_index]
    pbr = handle_material["pbrMetallicRoughness"]
    pbr["baseColorFactor"] = [1, 1, 1, 1]
    pbr["baseColorTexture"] = {"index": albedo, "texCoord": 0}
    pbr["roughnessFactor"] = roughness
    handle_material["normalTexture"] = {"index": normal, "texCoord": 0, "scale": 1.0}
    handle_material["extras"] = {"source_material": "Handle_Walnut",
                                    "baked_from": Path(bpy.data.filepath).name,
                                    "bake_resolution": args.size}
    for node in document["nodes"]:
        if "material_set" in node.get("extras", {}):
            node["extras"]["material_set"] = "PBR; original walnut albedo and normal baked to textures"
    # Catch accidental broad re-exports: seven surfaces and materials stay exact.
    for i, source_material in enumerate(original["materials"]):
        if i != handle_index:
            assert source_material == document["materials"][i]
    for source_mesh, baked_mesh in zip(original["meshes"], document["meshes"]):
        assert len(source_mesh["primitives"]) == len(baked_mesh["primitives"])
        for old, new in zip(source_mesh["primitives"], baked_mesh["primitives"]):
            if old.get("material") != handle_index:
                assert old == new
    assert original["nodes"][0:2] == document["nodes"][0:2]
    save_glb(output_path, document, binary)
    print("WOOD BAKE COMPLETE", json.dumps({"output": str(output_path),
          "size_bytes": output_path.stat().st_size, "vertices": len(baked_positions),
          "triangles": len(triangles), "roughness": roughness,
          "source_blend": bpy.data.filepath}), flush=True)


if __name__ == "__main__":
    main()
