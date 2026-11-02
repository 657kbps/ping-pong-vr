"""Run in Blender via MCP to export the visible hall without the separate table.

The source scene stays editable: evaluated modifiers are applied only to the
export, and the user's selection is restored. Textures are embedded in the GLB.
"""
import json
import struct
from pathlib import Path

import bpy


def export_hall():
    output = Path(__file__).resolve().parents[1] / "assets/models/ping_pong_hall_environment_lightmap_ready.glb"
    root = bpy.data.objects.get("LightmapRoot")
    if root is None:
        raise RuntimeError("Open the lightmap-ready hall Blender scene first")
    if bpy.context.mode != "OBJECT":
        raise RuntimeError("Switch to Object Mode before exporting the hall")
    selected = list(bpy.context.selected_objects)
    active = bpy.context.view_layer.objects.active
    objects = [root] + list(root.children_recursive)
    objects = [o for o in objects if o.visible_get() and not o.hide_render
               and o.type in {"EMPTY", "MESH", "CURVE"}]
    names = {o.name for o in objects}
    required = {"Hall_Static_Lightmapped", "Hall_DoubleDoor_ROOT",
                "Door_Left_ContinuousLeaf", "Door_Right_ContinuousLeaf"}
    if not required.issubset(names):
        raise RuntimeError("The visible hall is missing required double-door objects")
    try:
        bpy.ops.object.select_all(action="DESELECT")
        for obj in objects:
            obj.select_set(True)
        bpy.context.view_layer.objects.active = root
        status = bpy.ops.export_scene.gltf(
            filepath=str(output), check_existing=False, export_format="GLB",
            use_selection=True, use_visible=True, use_renderable=True,
            export_apply=True, export_texcoords=True, export_normals=True,
            export_tangents=False, export_materials="EXPORT", export_yup=True,
            export_animations=False, export_cameras=False, export_lights=False,
        )
        if "FINISHED" not in status:
            raise RuntimeError(f"glTF export failed: {status}")
    finally:
        bpy.ops.object.select_all(action="DESELECT")
        for obj in selected:
            obj.select_set(True)
        bpy.context.view_layer.objects.active = active
    with output.open("rb") as stream:
        stream.read(12)
        length, _ = struct.unpack("<II", stream.read(8))
        document = json.loads(stream.read(length))
    exported_names = {n.get("name") for n in document["nodes"]}
    if not required.issubset(exported_names):
        raise RuntimeError("Exported GLB is missing double-door objects")
    if "TableTennisTable_ROOT" in exported_names or "Hall_Doorway_Cutter" in exported_names:
        raise RuntimeError("Export unexpectedly contains the separate table or doorway cutter")
    return {"path": str(output), "bytes": output.stat().st_size,
            "nodes": len(document["nodes"]), "meshes": len(document["meshes"]),
            "images_embedded": all("bufferView" in i for i in document.get("images", [])),
            "source": bpy.data.filepath}


result = export_hall()
