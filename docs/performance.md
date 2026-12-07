# Performance & Maintenance Guide

This document defines the runtime rendering optimization contracts, GPU/CPU cost boundaries, and maintenance verification steps for Ping Pong VR. Lightmap and shader details are documented in [Lighting Pipeline](lighting.md); APK export settings are in [Android / PICO Build Guide](apk-build.md).

## Default Quality & Runtime Targets

Authoritative defaults are defined in [project.godot](../project.godot) and [scripts/main.gd](../scripts/main.gd):

| Setting | Default Value & Rationale |
| --- | --- |
| XR Render Scale | `XR_RENDER_SCALE = 1.0` (native OpenXR recommended stereo resolution) |
| MSAA | `anti_aliasing/quality/msaa_3d.mobile = 2` (4× on Android/mobile); `1` (2×) desktop default |
| Fixed Foveated Rendering (FFR) | Level 1 (`foveation_dynamic = false`), preserving full FOV |
| Eye-Tracked FFR & Subsampled Images | Disabled for PICO OpenXR runtime stability |
| Anisotropic Filtering | `anisotropic_filtering_level = 3` (8×) for lightmap atlas samplers |
| Display Refresh Rate | Requests **90 Hz** when advertised by the OpenXR runtime (~11.11 ms/frame budget) |
| Performance Levels | Requests `SUSTAINED_HIGH` CPU/GPU levels (subject to runtime thermal control) |
| Fixed Physics Rate | **180 Hz** (~5.56 ms/step; ~2 physics ticks per 90 Hz display frame) |
| Renderers | Mobile / D3D12 (Windows desktop); Compatibility via `.mobile` override (Android/PICO) |

Requesting 90 Hz or observing 90 Hz refresh in startup logs does not prove frames finish within 11.11 ms. Static camera sweeps miss real-match GPU loads (looking downward, leaning near the net, close-range paddles). Confirm build mode before testing, as release and interactive diagnostics APKs ignore legacy `performance.json` overrides.

## Runtime Cycles Static Batching

At startup, [scripts/main.gd](../scripts/main.gd) clears any residual `LightmapGI.light_data` and invokes [scripts/cycles_static_batching.gd](../scripts/cycles_static_batching.gd), batching eligible fixed hardware under `Hall_DoubleDoor_ROOT` (`MergedCyclesDoorHardware`) and `Table/TableModel` (`MergedCyclesTableHardware`). The already-merged `Hall_Static_Lightmapped` mesh is kept intact.

Batch grouping keys on material instance, render layer, shadow-casting setting, and GI mode so hall vs. table atlases, culling variants, and tabletop sheen remain distinct. Key invariants to preserve:

- Transform vertices into the batch parent space and normals via inverse-transpose; preserve UV0, UV2, and vertex colors.
- Flip triangle winding across base geometry and all LODs when a transform has negative determinant; skip singular transforms.
- Retain imported mesh LOD indices scaled by transform magnitude.
- Hide original nodes only after replacement batches are created without deleting nodes or moving colliders; repeated calls return the cached report idempotently.
- Never batch glass or the six deformable soft-net meshes (`Net_Vertical_Cords`, `Net_Horizontal_Cords`, `Net_Bottom_Band`, `Net_Top_Tape`, `Net_Side_Binding_Far`, `Net_Side_Binding_Near`). Fixed posts and clamps may batch normally.
- Keep `Tabletop_Play_Surface` on its dedicated `table_sheen = 0.15` shader ([cycles_room_display.gdshader](../assets/shaders/cycles_room_display.gdshader)) with procedural white border/center lines; ordinary static surfaces use the sheen-free [base display shader](../assets/shaders/cycles_room_display_base.gdshader).
- Skip meshes with child nodes, overlays, skins, blend shapes, custom visibility ranges/LOD bias, unsupported materials, missing normals, or missing UV2.

Startup logs `CYCLES_STATIC_BATCHES` with actual mesh/surface/batch counts.

## Guarded Backface Culling

Both Cycles shaders default to `cull_back`, while [scripts/cycles_room_material.gd](../scripts/cycles_room_material.gd) selects cached `cull_disabled` variants whenever [scripts/static_mesh_culling.gd](../scripts/static_mesh_culling.gd) cannot prove safety. Even though source GLBs mark materials `doubleSided = true`, the classifier welds vertices across surfaces within ~1 µm, discards degenerate triangles, verifies every undirected edge has exactly two oppositely oriented half-edges, and confirms negative signed volume per connected component (outward-facing under Godot's clockwise winding). Open, non-manifold, inward-wound, or near-zero-volume meshes remain double-sided; results are cached in mesh metadata.

Maintenance exceptions:

| Mesh / Component | Policy |
| --- | --- |
| `Hall_Static_Lightmapped` | Mixed topology and cross-material joins; rely on conservative fallback rather than manual forcing |
| `Door_*_ContinuousLeaf` | ~46 mm closed solid leaves; eligible for culling after checking both sides and edges |
| Tabletop, legs, aprons, trims | Evaluated geometrically; procedural lines do not add separate thin geometry |
| Hardware details & clamps | Small/non-manifold details fall back conservatively without static whitelists |
| `Hall_Light_Linear_Fixture` | Contains inward-wound closed components; keep dedicated double-sided unshaded materials |
| Window & door glass | Dedicated unshaded transparent double-sided materials on layer 2 |
| Dynamic soft net | Managed by [scripts/soft_net.gd](../scripts/soft_net.gd); excluded from static batches |

## Lighting Cost Boundaries

Static room surfaces are unshaded with GI and shadow casting disabled. [scripts/static_lighting_optimizer.gd](../scripts/static_lighting_optimizer.gd) places static surfaces on layer 1 and dynamic surfaces (ball, paddles, soft net, glass) on layer 2, restricting the two `AreaLight3D` lights (`shadow_enabled = false`) to `light_cull_mask = 2`. Metallic net posts/clamps use the offline cubemap ([hall_static.res](../assets/reflections/hall_static.res)) with zero runtime reflection probes.

## Dynamic Paddles & Soft Net

- [scripts/paddle.gd](../scripts/paddle.gd): Runs the conservative culling classifier on source paddle geometry before duplication; untextured rubber uses vertex diffuse lighting with specular disabled, while wood blade layers and handle keep normal/albedo maps. Sets `lod_bias = 64` on held paddles to prevent wide-FOV XR LOD simplification from exposing blade core layers through thin rubber sheets at grazing angles.
- [scripts/soft_net.gd](../scripts/soft_net.gd): Preserves all six deformable components on layer 2 using vertex diffuse lighting (`diffuse_lambert`, `specular_disabled`) and guarded culling on closed pre-subdivision source meshes. See [Single-Mode Soft Net](net-modal-bow.md) for solver and allocation details.

## Post-Update Verification

After updating models or rendering scripts, verify UV2 preservation, LODs, material grouping, soft-net batch exclusion, and lighting layers:

```sh
godot --headless --editor --import --xr-mode off --path .
godot --headless --xr-mode off --path . --script res://tests/cycles_batching_test.gd
godot --headless --xr-mode off --path . --script res://tests/dynamic_lighting_test.gd
godot --headless --xr-mode off --path . --scene res://tests/runtime_test.tscn -- --no-debug-log

# Graphical desktop batching/culling comparison
godot --xr-mode off --path . --rendering-method gl_compatibility --script res://tools/cycles_optimization_probe.gd

# Graphical camera-view captures
godot --path . --xr-mode off --rendering-method mobile --rendering-driver vulkan \
  --resolution 1200x800 --script res://tools/render_cycles_match.gd -- --prefix=check
```

Inspect screenshots across hall panoramas, door interiors/exteriors, under-table corners, tabletop line grazing views, window corners, and upward fixture angles for missing faces, atlas misalignment, glass artifacts, net deformation errors, or LOD pops.
