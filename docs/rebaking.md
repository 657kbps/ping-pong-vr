# Rebaking & Asset Update Guide

This document details the workflows for rebaking Cycles lightmaps, paddle blade wood textures, and offline metallic net-post reflections. For color-space and shader architecture details, see [Lighting Pipeline](lighting.md); for runtime batching and culling rules, see [Performance & Maintenance](performance.md).

## When Rebaking Is Required

- **Static geometry, UV, material, or light changes**: Re-export GLBs and regenerate the paired Cycles atlases.
- **Room appearance or lighting changes**: Recapture the offline cubemap used by net posts and clamps.
- **Combined updates**: Complete Cycles baking and Godot asset import *before* capturing metallic reflections so the cubemap reflects the updated arena.

## 1. Cycles Lightmap & Arena Model Updates

1. Update models in an isolated copy of the Blender source scene, preserving `LightmapRoot`, `TableTennisTable_ROOT`, door hinges, glass, fixtures, and dynamic soft-net node names and hierarchies. Add any new dynamic meshes to the exclusions in [cycles_static_batching.gd](../scripts/cycles_static_batching.gd).
2. Run [tools/bake_cycles_room.py](../tools/bake_cycles_room.py):
   ```sh
   blender --background .tools/cycles-match/source-new.blend --python tools/bake_cycles_room.py
   ```
   The script prefers OptiX/CUDA and falls back to CPU if unavailable, baking with AgX, `AgX - Medium High Contrast`, and `+0.1` exposure.
3. Keep each GLB paired strictly with its generated atlases (never mix new UV2 layouts with old atlases):

   | Model | Linear Atlas | Default Display Atlas |
   | --- | --- | --- |
   | [Hall GLB](../assets/models/ping_pong_hall_environment_lightmap_ready.glb) | [Hall EXR](../assets/lightmaps/cycles_hall.exr) | [Hall AgX PNG](../assets/lightmaps/cycles_hall_agx.png) |
   | [Table GLB](../assets/models/ping_pong_table.glb) | [Table EXR](../assets/lightmaps/cycles_table.exr) | [Table AgX PNG](../assets/lightmaps/cycles_table_agx.png) |

4. Inspect `tests/results/cycles-match/bake_manifest.json` to verify source paths, mesh lists, atlas sizes, and bake settings.
5. Re-import in Godot while preserving imported LODs and UV2 (do not re-unwrap UV2). Tabletop boundary/center lines are drawn procedurally from `TABLETOP_*` constants in `cycles_room_material.gd`—update those constants if table line geometry changes.

If a Linux distribution Blender build reports `OpenColorIO ... config.ocio ... version 2.5 ... not able to load`, create a patched compatibility copy of `colormanagement` and pass `OCIO=/tmp/ocio/config.ocio`:

```sh
rm -rf /tmp/ocio
cp -a /usr/share/blender/5.2/datafiles/colormanagement /tmp/ocio
sed -i 's/^ocio_profile_version: 2.5/ocio_profile_version: 2.4/' /tmp/ocio/config.ocio
OCIO=/tmp/ocio/config.ocio blender --background .tools/cycles-match/source-new.blend --python tools/bake_cycles_room.py
```

Re-import in Godot from the repository root:

```sh
# Linux
godot --headless --editor --import --xr-mode off --path .

# Windows PowerShell
& '.\.tools\godot\Godot_v4.7.2-stable_win64_console.exe' --headless --editor --import --xr-mode off --path .
```

## 2. Paddle Blade Wood Texture Baking

The five-ply paddle blade uses procedural wood in Blender, baked to PBR albedo and normal maps in the runtime GLB. After updating blade geometry or wood materials (and running `bake_paddle_wood.py` for the handle if needed), bake the blade textures:

```sh
blender --background /path/to/ping_pong_paddle.blend --python tools/bake_paddle_blade.py -- \
  --input assets/models/table_tennis_paddle.glb \
  --output .tools/paddle-export/table_tennis_paddle-blade.glb --size 512
```

This updates only `Blade_Limba_Outer`, `Blade_Wenge_Layer`, and `Blade_Ayous_Core` UVs, albedo, and normal textures while preserving material order, node transforms, and handle textures. Inspect `.tools/paddle-export/blade-*-albedo.png` and `blade-*-normal.png`, copy the updated GLB to `assets/models/table_tennis_paddle.glb`, and re-import. Keep `meshes/force_disable_compression` enabled on the GLB import settings so UV seam vertices remain weldable for guarded backface culling.

## 3. Offline Net-Post Metallic Reflection Rebaking

Run [tools/bake_net_reflection.gd](../tools/bake_net_reflection.gd) in a graphical GPU session (do not pass `--headless`):

```sh
# Linux (Vulkan)
godot --xr-mode off --path . --rendering-method mobile --rendering-driver vulkan --script res://tools/bake_net_reflection.gd

# Windows PowerShell (D3D12)
& '.\.tools\godot\Godot_v4.7.2-stable_win64_console.exe' --xr-mode off --path . --rendering-method mobile --rendering-driver d3d12 --script res://tools/bake_net_reflection.gd
```

The script captures all six cubemap faces from `(0, 0.85, 0)` with table visuals hidden to avoid self-reflection, validates 30 world-direction GPU samples against the saved resource (requiring max RGB error `<= 0.025`), and writes:

- [assets/reflections/hall_static.res](../assets/reflections/hall_static.res): 512 × 512 × 6 RGBA16F cubemap with 10 mipmap levels
- `tests/results/reflection-face-{px,nx,py,ny,pz,nz}.png`: Visual inspection faces

Verify material bindings, cubemap mipmaps, static batching, and lighting layers:

```sh
godot --headless --xr-mode off --path . --script res://tests/cycles_batching_test.gd
godot --headless --xr-mode off --path . --script res://tests/dynamic_lighting_test.gd
```

## Deprecated LightmapGI Pipeline

All legacy `LightmapGI` baking plugins, offline door/table batching scripts, and `arena.lmbake` / `arena.exr` artifacts have been removed. Do not reintroduce `LightmapGI` baking. Note that `tools/bake_arena.gd`, `tools/bake_arena_editor.gd`, and `tools/arena_baker.gd` serialize [scenes/arena.tscn](../scenes/arena.tscn) from [RoomBuilder](../scripts/room_builder.gd) and are unrelated to Cycles baking—always review manual scene edits before running them.
