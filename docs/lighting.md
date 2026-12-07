# Lighting Pipeline Specification

Target Toolchain: Blender 5.2.3 LTS, Godot 4.7.2

This document describes the production lighting pipeline used for static arena rendering, dynamic lighting separation, shadow rendering, and Cycles rebaking.

## 1. Architecture Summary

Ping Pong VR pairs **offline Blender Cycles baking** for static geometry with **minimal runtime lighting** for dynamic gameplay objects:

| Component | Implementation |
| --- | --- |
| Static Room Lighting | Baked in Blender Cycles to HDR atlases; rendered unshaded in Godot |
| Hall Atlas | `assets/lightmaps/cycles_hall.exr` (4096 × 4096) |
| Table Atlas | `assets/lightmaps/cycles_table.exr` (2048 × 2048) |
| Runtime Display Atlases | Paired `_agx.png` display-referred atlases (default runtime path) |
| Environment | Daylight solid background color, Linear tonemap, Exposure 1.0, no post-grading |
| Dynamic Lights | Two `AreaLight3D` nodes only: `WindowDaylight` and `LinearFixture` |
| Dynamic Shadows | Lightweight contact-shadow quads on ball and paddles; real-time `AreaLight3D` shadow maps disabled |
| Renderers | Mobile / D3D12 (Windows desktop), Compatibility via `.mobile` override (Android/PICO) |
| Bake Engine | Cycles (GPU OptiX), 48 samples, 12 bounces, denoising enabled |

Core principle: **Cycles solves global illumination accurately offline; Godot composites baked radiance with lightweight dynamic objects in real time.**

## 2. Data Flow

```text
Blender Source Scene
  └─ Cycles (OptiX, 48 samples, 12 bounces)
       ├─ cycles_hall.exr / cycles_hall_agx.png   (4096²)
       ├─ cycles_table.exr / cycles_table_agx.png (2048²)
       └─ glTF Export (hierarchy, UV0, UV2 preserved)
             ↓
assets/models/ping_pong_hall_environment_lightmap_ready.glb
assets/models/ping_pong_table.glb
             ↓
Godot scenes/arena.tscn
  ├─ Static surfaces: cycles_room(_display).gdshader sampling UV2 atlas
  ├─ Dynamic objects: ball, paddles, soft net on live lighting layer 2
  ├─ Two AreaLight3D nodes: WindowDaylight + LinearFixture
  └─ Environment: daylight BG_COLOR
```

## 3. Blender Cycles Baking

### 3.1 Input Isolation

Source `.blend` scenes are kept outside Git under `.tools/cycles-match/source-new.blend`. Running, testing, and exporting existing repository assets does not require Blender or rebaking; art modifications require provisioning the source `.blend` and external textures first. Always work on an isolated copy (`bpy.ops.wm.save_as_mainfile(..., copy=True)`).

### 3.2 Bake Configuration

Script: [tools/bake_cycles_room.py](../tools/bake_cycles_room.py)

Color management values (View Transform, Look, Exposure) are inherited from the input `.blend` file—verify them before rebaking:

- **Engine / Device**: Cycles, GPU / OptiX (falls back to CPU if no GPU is available)
- **Samples / Max Bounces / Denoise**: 48 samples, 12 bounces, Denoise enabled
- **Atlas Resolutions**: Hall 4096 × 4096, Table 2048 × 2048, Margin 12 px
- **Bake Type / Passes**: `COMBINED` (Direct, Indirect, Color, Diffuse, Glossy, Transmission, Emit)
- **Color Management**: AgX, `AgX - Medium High Contrast`, Exposure `0.1`

### 3.3 Bake Targets & UV2 Generation

Baking roots are `LightmapRoot` (hall) and `TableTennisTable_ROOT` (table), processing visible renderable `Mesh`/`Curve` objects:

1. Preserve original `UVMap` (`UV0`).
2. Add `CyclesBakeUV` as `UV2`.
3. Run shared Smart UV Project across targets (Angle Limit 66°, Island Margin 0.008, Area Weight 1.0, Correct Aspect, Scale to Bounds).
4. Skip materials containing `Glass` to preserve transparency.
5. Temporarily duplicate and join targets during baking to eliminate Cycles per-object sync overhead on small hardware parts, then discard the temporary object without altering the exported hierarchy.

### 3.4 Bake Outputs

| Artifact | Purpose |
| --- | --- |
| `assets/lightmaps/cycles_hall.exr` | Scene-linear Rec.709 HDR radiance for the hall |
| `assets/lightmaps/cycles_hall_agx.png` | Display-referred AgX PNG atlas (default runtime) |
| `assets/lightmaps/cycles_table.exr` | Scene-linear HDR radiance for the table |
| `assets/lightmaps/cycles_table_agx.png` | Display-referred AgX PNG atlas (default runtime) |
| `assets/models/ping_pong_hall_environment_lightmap_ready.glb` | Hall, doors, and fixtures with UV2 |
| `assets/models/ping_pong_table.glb` | Table, net posts, and net geometry |
| `tests/results/cycles-match/bake_manifest.json` | Provenance manifest (source, samples, bounces, resolution, meshes) |

`_agx.png` files are already **display-referred** (baked through AgX and +0.1 exposure), so Godot must use a Linear tonemap with Exposure 1.0 to avoid double tone-mapping. EXRs preserve scene-linear radiance for `--linear-atlas` diagnostics and future re-grading.

### 3.5 Memory & Resolution Budget

Runtime RGBA8 PNGs with mipmaps occupy ~85 MiB (4096²) + ~21 MiB (2048²) ≈ 107 MiB VRAM uncompressed. Mobile builds strip unused linear EXR imports by default (see [APK Build Guide](apk-build.md)). Any resolution or compression change must be visually checked against [tests/fixtures/cycles/views.json](../tests/fixtures/cycles/views.json).

## 4. Godot Static Atlas Materials

### 4.1 `cycles_room_material.gd`

[scripts/cycles_room_material.gd](../scripts/cycles_room_material.gd) binds atlases via `apply_meshes(wrapper, atlas_path)`:

- Selects `_agx.png` when present unless `--linear-atlas` is passed; otherwise loads the `.exr`.
- Disables `gi_mode` (`GI_MODE_DISABLED`) and `cast_shadow` (`SHADOW_CASTING_SETTING_OFF`).
- Assigns standard static surfaces to render layer 1 with unshaded Cycles shaders, `Net_*` parts to layer 2 (preserving `SoftNet` deformation), glass to transparent unshaded materials on layer 2, and `Hall_Light_Linear_Fixture` to dedicated unshaded diffuser/frame materials.
- Splits `Tabletop_Play_Surface` on the PNG path into two surface overrides: the blue shell uses an AgX-matched display-referred `Color` (`source_color` uniform, avoiding `Vector3` which breaks display-space color handling on the Compatibility renderer) plus `table_sheen = 0.15` grazing highlight (`grazing^4`), while the `Tabletop_Lines_Texture` slot draws ITTF 20 mm borders and 3 mm center line procedurally from UV/physical dimensions without texture mipmaps or extra geometry.

Both `cycles_room.gdshader` and `cycles_room_display.gdshader` default to `cull_back` when [scripts/static_mesh_culling.gd](../scripts/static_mesh_culling.gd) proves the welded mesh is closed, manifold, and outward-wound under Godot's clockwise winding convention; unverified or open meshes share a `cull_disabled` variant.

### 4.2 Hall, Table & Runtime Batching

- [scripts/hall_model.gd](../scripts/hall_model.gd) and [scripts/table_model.gd](../scripts/table_model.gd) load Cycles atlases directly (legacy `LightmapGI` paths have been removed); `table_model.gd` also binds [assets/materials/net_silver.tres](../assets/materials/net_silver.tres) using the pre-captured cubemap [assets/reflections/hall_static.res](../assets/reflections/hall_static.res) to `Net_Post_Chrome` and `Clamp_Black_Anodized`.
- [scripts/main.gd](../scripts/main.gd) clears any leftover `LightmapGI.light_data`, runs [scripts/cycles_static_batching.gd](../scripts/cycles_static_batching.gd) for door and table hardware, and in VR matches runs [scripts/static_lighting_optimizer.gd](../scripts/static_lighting_optimizer.gd) to isolate static meshes on layer 1 from dynamic meshes (`Net_*`, glass, ball, paddles) on layer 2 with `Light3D.light_cull_mask = 2`.

## 5. Environment & Real-Time Lights

`RoomEnvironment` in `scenes/arena.tscn` (mirrored by `RoomBuilder._build_environment()`) sets `background_mode = 1` (`BG_COLOR`) with `background_color = Color(1, 0.96414083, 0.93293536)`, providing soft daylight ambient light (`ambient_light_source = BG`), Linear tonemap, Exposure 1.0, and no Glow/SSAO/SSIL/SDFGI.

Two `AreaLight3D` nodes illuminate dynamic objects on layer 2 with `shadow_enabled = false`:

| Node | Position | Size | Color | Energy | Range |
| --- | --- | --- | --- | ---: | ---: |
| `WindowDaylight` | `(0, 2.0, -6.25)` | `6 × 2 m` | `(0.94, 0.97, 1.0)` | 4.0 | 18 m |
| `LinearFixture` | `(0, 2.8877, 4.90)` | `3.5 × 0.5 m` | `(1.0, 1.0, 1.0)` | 1.2 | 8 m |

## 6. Transparent Glass & Fixture Special Cases

- **Window Glass** (`Hall_Window_Glass_LightmapReady`): Unshaded, `TRANSPARENCY_ALPHA`, `Color(0.776, 0.871, 0.880, 0.06)`, double-sided, layer 2.
- **Door Vision Glass** (`Door_Left_VisionGlass` / `Door_Right_VisionGlass`): Unshaded, `TRANSPARENCY_ALPHA`, `Color(0.80, 0.90, 0.93, 0.10)`, double-sided, layer 2.
- **Linear Fixture** (`Hall_Light_Linear_Fixture`): Uses dedicated unshaded white diffuser (`Color(1.0, 1.0, 1.0)`) and dark frame (`Color(0.02, 0.024, 0.03)`) materials so blank atlas regions do not render black.

## 7. Shadows

1. **Static Shadows**: Baked into the Cycles atlases (window light, room indirect occlusion, and table/post floor shadows via `TableShadowCasters`), eliminating real-time shadow-map shimmer in VR.
2. **Dynamic Contact Shadows**: `BallShadow` ([ball.gd](../scripts/ball.gd)) and `PaddleShadow` ([paddle.gd](../scripts/paddle.gd)) project lightweight transparent quads onto the table or floor (max alpha ~0.16, height-faded, with sub-millimeter tracking damping on the paddle).

## 8. Rebaking & Verification Commands

```sh
# 1. Bake Cycles atlases and GLBs in Blender
blender --background .tools/cycles-match/source-new.blend --python tools/bake_cycles_room.py

# 2. Re-import updated assets in Godot
godot --headless --editor --import --xr-mode off --path . --log-file tests/results/import.log

# 3. Capture matching camera views (graphical session)
godot --path . --xr-mode off --rendering-method mobile --rendering-driver vulkan \
  --resolution 1200x800 --script res://tools/render_cycles_match.gd -- --prefix=after

# 4. Run lighting/environment regressions
godot --headless --xr-mode off --path . --scene res://tests/hall_environment_test.tscn -- --no-debug-log
godot --headless --xr-mode off --path . --scene res://tests/runtime_test.tscn -- --no-debug-log
```

## 9. Maintenance Checklist

1. Rebake atlases whenever static geometry, UVs, or Blender lights change.
2. Parent new static meshes under `LightmapRoot` or `TableTennisTable_ROOT`.
3. Include `Glass` in transparent glass material names so they are excluded from opaque baking.
4. Always regenerate `_agx.png` alongside `.exr` atlases; runtime defaults use `_agx.png`.
5. Keep Linear tonemap and Exposure 1.0 for AgX PNGs.
6. Do not reintroduce `LightmapGI` nodes or legacy GI fallbacks.
7. Keep `AreaLight3D` shadows disabled; static unshaded surfaces ignore real-time shadow maps.
8. Verify tabletop color and sheen across both Mobile (desktop) and Compatibility (PICO) renderers.
