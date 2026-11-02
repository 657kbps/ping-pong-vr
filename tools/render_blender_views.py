"""Render the current Blender scene at the matched comparison views.

Run:
blender --background .tools/cycles-match/source-new.blend --python tools/render_blender_views.py -- new
"""
import bpy
import json
import sys
from pathlib import Path

BASE = Path(__file__).resolve().parents[1]
OUT = BASE / 'tests/results/cycles-match'
OUT.mkdir(parents=True, exist_ok=True)
TAG = sys.argv[sys.argv.index('--') + 1] if '--' in sys.argv else 'blender'
views = json.loads((BASE / 'tests/fixtures/cycles/views.json').read_text())
scene = bpy.context.scene
scene.render.resolution_x = 1200
scene.render.resolution_y = 800
scene.render.resolution_percentage = 100
scene.render.image_settings.file_format = 'PNG'
scene.cycles.samples = 48
scene.cycles.use_denoising = True
for view in views:
    scene.camera = bpy.data.objects[view['name']]
    path = OUT / f'{TAG}_{view["name"]}.png'
    scene.render.filepath = str(path)
    bpy.ops.render.render(write_still=True)
    print('REFERENCE_DONE', view['name'], path, flush=True)
print('REFERENCE_ALL_DONE', flush=True)
