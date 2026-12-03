"""Bake the current Blender room in an isolated copy, preserving the open source.
Run: blender --background .tools/cycles-match/source-new.blend --python tools/bake_cycles_room.py
"""
import bpy, json, math, time
from pathlib import Path
BASE=Path(__file__).resolve().parents[1]
OUT=BASE/'tests/results/cycles-match'
OUT.mkdir(parents=True, exist_ok=True)
ASSETS=BASE/'assets/lightmaps'
ASSETS.mkdir(parents=True,exist_ok=True)
s=bpy.context.scene
# Use OptiX/CUDA when available; Linux packages built without GPU support and
# headless workstations fall back to CPU with identical bake settings.
prefs=bpy.context.preferences.addons['cycles'].preferences
gpu_type=None
for candidate in ('OPTIX','CUDA'):
    try:
        prefs.compute_device_type=candidate
    except TypeError:
        continue
    prefs.get_devices()
    devices=[d for d in prefs.devices if d.type==candidate]
    if devices:
        gpu_type=candidate
        break
if gpu_type:
    for d in prefs.devices: d.use=d.type==gpu_type
    s.cycles.device='GPU'
else:
    prefs.compute_device_type='NONE'
    s.cycles.device='CPU'
print('BAKE_DEVICE',s.cycles.device,gpu_type or 'CPU',flush=True)
# The project baseline is AgX with medium-high contrast and exposure 0.1.
# Refuse to bake a display atlas with a stale fallback transform.
try:
    s.view_settings.view_transform='AgX'
    s.view_settings.look='AgX - Medium High Contrast'
except Exception as exc:
    raise RuntimeError('Cycles bake requires AgX color management; fix Blender OCIO config or set OCIO') from exc
s.view_settings.exposure=0.1
s.cycles.samples=48
s.cycles.use_denoising=True
# Honour the authored path depth (12 in the updated room); the previous
# pipeline used 8, which is not enough once the emissive linear fixture and
# its indirect bounce are part of the scene.
s.cycles.max_bounces=12
s.render.resolution_x=1200;s.render.resolution_y=800;s.render.resolution_percentage=100
s.render.image_settings.file_format='PNG'
views=json.loads((BASE/'tests/fixtures/cycles/views.json').read_text())
for v in views:
    s.camera=bpy.data.objects[v['name']]
    s.render.filepath=str(OUT/('blender_'+v['name']+'.png'))
    if not Path(s.render.filepath).exists():
        bpy.ops.render.render(write_still=True)
    print('REFERENCE_DONE',v['name'],flush=True)

manifest={'source':bpy.data.filepath,'samples':s.cycles.samples,'bounces':s.cycles.max_bounces,'device':s.cycles.device,'view_transform':s.view_settings.view_transform,'look':s.view_settings.look,'exposure':s.view_settings.exposure,'groups':{}}

def bake_group(root_name, atlas_name, resolution, export_name):
    root=bpy.data.objects[root_name]
    objects=[o for o in root.children_recursive if o.visible_get() and not o.hide_render and o.type in {'MESH','CURVE'}]
    # Transparency remains authored and uses the live environment. It must not
    # become an opaque lightmapped surface.
    targets=[o for o in objects if not any('Glass' in m.name for m in o.data.materials if m)]
    bpy.ops.object.select_all(action='DESELECT')
    for o in targets:o.select_set(True)
    bpy.context.view_layer.objects.active=targets[0]
    bpy.ops.object.convert(target='MESH')
    targets=list(bpy.context.selected_objects)
    for o in targets:
        o.data=o.data.copy()
        while len(o.data.uv_layers)>1:o.data.uv_layers.remove(o.data.uv_layers[-1])
        if not o.data.uv_layers:o.data.uv_layers.new(name='UVMap')
        o.data.uv_layers[0].active_render=True
        uv=o.data.uv_layers.new(name='CyclesBakeUV')
        o.data.uv_layers.active=uv
    bpy.ops.object.mode_set(mode='EDIT')
    bpy.ops.mesh.select_all(action='SELECT')
    bpy.ops.uv.smart_project(angle_limit=math.radians(66),island_margin=0.008,area_weight=1.0,correct_aspect=True,scale_to_bounds=True)
    bpy.ops.object.mode_set(mode='OBJECT')
    cached=ASSETS/(atlas_name+'.exr')
    image=bpy.data.images.new(atlas_name,width=resolution,height=resolution,alpha=False,float_buffer=True)
    image.colorspace_settings.name='Linear Rec.709'
    materials=set()
    for o in targets:
        for slot in o.material_slots:
            if slot.material:materials.add(slot.material)
    for mat in materials:
        mat.use_nodes=True
        for n in mat.node_tree.nodes:n.select=False
        n=mat.node_tree.nodes.new('ShaderNodeTexImage');n.name='CyclesRoomBakeTarget';n.image=image;n.select=True
        mat.node_tree.nodes.active=n
    s.render.bake.use_pass_direct=True
    s.render.bake.use_pass_indirect=True
    s.render.bake.use_pass_color=True
    s.render.bake.use_pass_diffuse=True
    s.render.bake.use_pass_glossy=True
    s.render.bake.use_pass_transmission=True
    s.render.bake.use_pass_emit=True
    s.render.bake.margin=12
    s.render.bake.use_clear=True
    print('BAKE_START',atlas_name,len(targets),resolution,flush=True)
    # One temporary joined target avoids a separate Cycles scene sync for
    # every small hinge and screw. Original UV2 and hierarchy are retained.
    bpy.ops.object.duplicate(linked=False)
    copies=list(bpy.context.selected_objects)
    bpy.context.view_layer.objects.active=copies[0]
    bpy.ops.object.join()
    joined=bpy.context.object
    for o in targets:o.hide_render=True
    bpy.ops.object.bake(type='COMBINED',uv_layer='CyclesBakeUV',margin=12,use_clear=True)
    bpy.data.objects.remove(joined,do_unlink=True)
    for o in targets:o.hide_render=False
    image.filepath_raw=str(ASSETS/(atlas_name+'.exr'))
    image.file_format='OPEN_EXR'
    image.save()
    # Save Blender's exact AgX look as an alternate display-referred atlas.
    # Godot can use this with linear tonemapping to avoid applying AgX twice.
    image.save_render(str(ASSETS/(atlas_name+'_agx.png')),scene=s)
    for mat in materials:
        for n in list(mat.node_tree.nodes):
            if n.name=='CyclesRoomBakeTarget':mat.node_tree.nodes.remove(n)
    for o in targets:
        o.data.uv_layers.active_index=0
        o.data.uv_layers[0].active_render=True
    bpy.ops.object.select_all(action='DESELECT')
    root.select_set(True)
    for o in root.children_recursive:
        if o.visible_get() and not o.hide_render and o.type in {'MESH','CURVE','EMPTY'}:o.select_set(True)
    bpy.context.view_layer.objects.active=root
    bpy.ops.export_scene.gltf(filepath=str(BASE/'assets/models'/export_name),check_existing=False,export_format='GLB',use_selection=True,use_visible=True,use_renderable=True,export_apply=True,export_texcoords=True,export_normals=True,export_materials='EXPORT',export_image_format='NONE',export_yup=True,export_animations=False,export_cameras=False,export_lights=False)
    manifest['groups'][atlas_name]={'resolution':resolution,'meshes':[o.name for o in targets],'export':export_name}
    (OUT/'bake_manifest.json').write_text(json.dumps(manifest,indent=2))
    print('BAKE_DONE',atlas_name,flush=True)

bake_group('LightmapRoot','cycles_hall',4096,'ping_pong_hall_environment_lightmap_ready.glb')
bake_group('TableTennisTable_ROOT','cycles_table',2048,'ping_pong_table.glb')
print('CYCLES_ROOM_COMPLETE',flush=True)
