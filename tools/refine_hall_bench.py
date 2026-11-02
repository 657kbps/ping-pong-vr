"""Complete the hall bench frame in the connected Blender source scene.

The existing merged hall, its UVs, doorway modifier, and bench stay intact.
New rounded steel members connect the floating centre stretcher to both leg
pairs and form a rectangular support immediately under the timber seat.
"""
from pathlib import Path
import math

import bpy
import bmesh
from mathutils import Matrix, Vector


def refine_bench():
    project = Path(__file__).resolve().parents[1]
    source_path = bpy.data.filepath
    hall = bpy.data.objects.get("Hall_Static_Lightmapped")
    root = bpy.data.objects.get("LightmapRoot")
    if hall is None or root is None or bpy.context.mode != "OBJECT":
        raise RuntimeError("Open the authored hall in Object Mode first")
    if bpy.data.objects.get("Hall_Bench_Frame_Lightmapped") is not None:
        raise RuntimeError("Bench frame already exists; inspect it instead of duplicating it")
    if not source_path:
        raise RuntimeError("Save the source scene before refining it")

    # These bounds are measured from the source bench, not from Godot axes.
    points = [hall.matrix_world @ v.co for v in hall.data.vertices]
    bench_faces = [p for p in hall.data.polygons
                   if "Bench" in hall.material_slots[p.material_index].name]
    adj = {i: set() for p in bench_faces for i in p.vertices}
    for edge in hall.data.edges:
        a, b = edge.vertices
        if a in adj and b in adj:
            adj[a].add(b)
            adj[b].add(a)
    unseen = set(adj)
    parts = []
    while unseen:
        pending = [unseen.pop()]
        indices = set(pending)
        while pending:
            for neighbor in adj[pending.pop()]:
                if neighbor in unseen:
                    unseen.remove(neighbor)
                    indices.add(neighbor)
                    pending.append(neighbor)
        lo = Vector([min(points[i][axis] for i in indices) for axis in range(3)])
        hi = Vector([max(points[i][axis] for i in indices) for axis in range(3)])
        material = hall.material_slots[next(p.material_index for p in bench_faces
                                          if p.vertices[0] in indices)].name
        parts.append((lo, hi, material))
    seat = next((lo, hi) for lo, hi, mat in parts if mat == "Hall_Bench_Oak")
    legs = [(lo, hi) for lo, hi, mat in parts
            if mat == "Hall_Bench_Steel" and hi.z - lo.z > 0.4]
    stretcher = next((lo, hi) for lo, hi, mat in parts
                     if mat == "Hall_Bench_Steel" and hi.x - lo.x > 1.0)
    if len(legs) != 4:
        raise RuntimeError("Expected the existing four-leg bench")
    centres = [(lo + hi) * 0.5 for lo, hi in legs]
    left, right = min(p.x for p in centres), max(p.x for p in centres)
    front, back = min(p.y for p in centres), max(p.y for p in centres)
    centre_y, centre_x = (front + back) * 0.5, (left + right) * 0.5
    tie_z = (stretcher[0].z + stretcher[1].z) * 0.5
    tube_width = legs[0][1].x - legs[0][0].x
    top_height = 0.030
    top_z = seat[0].z - top_height * 0.5
    members = []
    for side, x in [("Left", left), ("Right", right)]:
        members.append((side + "_LowerCrossmember", (x, centre_y, tie_z),
                        (tube_width, back - front, tube_width)))
        members.append((side + "_SeatCrossmember", (x, centre_y, top_z),
                        (tube_width, back - front, top_height)))
    for side, y in [("Front", front), ("Back", back)]:
        members.append((side + "_SeatRail", (centre_x, y, top_z),
                        (right - left, tube_width, top_height)))

    backup = project / ".tools/bench-backup"
    backup.mkdir(parents=True, exist_ok=True)
    backup_path = backup / "source-before-bench.blend"
    if backup_path.exists():
        raise RuntimeError("Source backup already exists; do not overwrite it")
    bpy.ops.wm.save_as_mainfile(filepath=str(backup_path), copy=True,
                              relative_remap=False, check_existing=False)
    selected = list(bpy.context.selected_objects)
    active = bpy.context.view_layer.objects.active
    mesh = bpy.data.meshes.new("Hall_Bench_Frame_Geometry")
    bm = bmesh.new()
    groups = []
    for name, centre, size in members:
        old_verts = set(bm.verts)
        transform = Matrix.Translation(Vector(centre)) @ Matrix.Diagonal(Vector((*size, 1.0)))
        verts = bmesh.ops.create_cube(bm, size=1.0, matrix=transform)["verts"]
        edges = list({edge for vert in verts for edge in vert.link_edges})
        # Final bevel topology precedes UV unwrapping, so every rounded face
        # receives its own valid UVs. Original hall geometry is untouched.
        bmesh.ops.bevel(bm, geom=edges, offset=0.0015, segments=2,
                        affect="EDGES", clamp_overlap=True)
        groups.append((name, set(bm.verts) - old_verts))
    bmesh.ops.recalc_face_normals(bm, faces=list(bm.faces))
    bm.verts.index_update()
    vertex_groups = [(name, [v.index for v in verts]) for name, verts in groups]
    bm.to_mesh(mesh)
    bm.free()
    frame = bpy.data.objects.new("Hall_Bench_Frame_Lightmapped", mesh)
    hall.users_collection[0].objects.link(frame)
    frame.parent = root
    frame.matrix_world = Matrix.Identity(4)
    frame.data.materials.append(bpy.data.materials["Hall_Bench_Steel"])
    for name, indices in vertex_groups:
        frame.vertex_groups.new(name=name).add(indices, 1.0, "REPLACE")
    frame["construction"] = "Two transverse lower ties connect the original stretcher to all four legs; four upper rails support the seat."
    frame["tube_edge_radius_m"] = 0.0015
    frame["member_count"] = len(members)
    try:
        bpy.ops.object.select_all(action="DESELECT")
        frame.select_set(True)
        bpy.context.view_layer.objects.active = frame
        mesh.uv_layers.new(name="UVMap")
        mesh.uv_layers.new(name="LightmapUV")
        mesh.uv_layers.active_index = 1
        bpy.ops.object.mode_set(mode="EDIT")
        bpy.ops.mesh.select_all(action="SELECT")
        bpy.ops.uv.smart_project(angle_limit=math.radians(66), island_margin=0.02,
                                 margin_method="FRACTION", correct_aspect=False)
        bpy.ops.object.mode_set(mode="OBJECT")
        for src, dst in zip(mesh.uv_layers[1].data, mesh.uv_layers[0].data):
            dst.uv = src.uv
        mesh.uv_layers.active_index = 0
        mesh.update()
        bpy.context.view_layer.update()
    finally:
        if bpy.context.mode != "OBJECT":
            bpy.ops.object.mode_set(mode="OBJECT")
        bpy.ops.object.select_all(action="DESELECT")
        for obj in selected:
            obj.select_set(True)
        bpy.context.view_layer.objects.active = active
    return {"source": source_path, "backup": str(backup_path),
            "object": frame.name, "members": [{"name": n, "centre": list(c),
            "size": list(s)} for n, c, s in members],
            "vertices": len(mesh.vertices), "faces": len(mesh.polygons),
            "uv_layers": [uv.name for uv in mesh.uv_layers],
            "original_hall_vertices": len(hall.data.vertices),
            "original_hall_modifiers": [m.name for m in hall.modifiers]}


result = refine_bench()
