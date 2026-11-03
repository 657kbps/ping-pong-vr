# Net deformation and swept-contact investigation

> Historical investigation of the previous cloth implementation. The current net uses the [single-bow model](net-modal-bow.md); the geometry, solver costs and deformation matrix below describe the earlier revision. Swept-contact/scoring fixes remain applicable, and current results belong to the latest test/device logs.

This investigation addresses faint net deformation and apparent ball pass-through. It leaves restitution, friction, patch mass, damping, solver iterations, and deformation impulses unchanged.

## Confirmed rendering defects

The imported horizontal cords have 252 vertices, all at the two post ends (`z = ±0.9m`). The white tape and bottom band likewise have no vertices in the interior width. The vertical cords have only two height rows. A vertex shader can move existing vertices, but cannot bend the middle of a long triangle between anchored endpoints.

A controlled 50mm central cloth dent produced a sampled physical displacement of 48.516mm. Before the fix, horizontal cords/tape had zero affected vertices, and the largest vertical-cord vertex displacement was only 11.337mm. The rendered weave therefore substantially underrepresented the solver state.

`net_deformation_mesh.gd` now pairs the authored coplanar triangles into axial quads and adds shared rings exactly at the existing physical grid planes (90mm across width, 25.417mm in height). It retains the original six-sided cord cross-sections, end caps, geometry bounds, normals, UVs, colors, and tangents. Fixed side bindings retain their original meshes. Prepared geometry is cached by source mesh, relative transform, grid origin, and spacing; repeating installation or creating another arena reuses it.

The vertex shader uses CPU-prepared `net_from_mesh` and `mesh_from_net` transforms, avoiding a per-vertex matrix inverse and world-space round trip. Six materials share one shader; the CPU refreshes their uniforms only when the support or corresponding mesh transform changes. Regression checks compare this mapping against the original affine expressions under translation, rotation, nonuniform scaling, and an independent mesh move.

Two other rendering mismatches are corrected:

- Texture coordinates now address the centers of the 21×7 particle texels. Previously normalized grid coordinates addressed texture cell boundaries, shifting interpolation away from the physical field.
- RGBA8 encoding now covers the existing maximum cloth displacement of ±170mm. Previously it clipped visible displacement at ±80mm while the solver permitted ±170mm.

Encoding still uses the existing Godot-compatible floor conversion. At the new range, one channel step is 1.333mm and a neutral byte of 127 decodes to −0.667mm. Previously the neutral offset was −0.314mm. No separate encoding redesign was introduced. Regression checks quantify the offset and verify a 120mm dent without saturation.

## Geometry and initialization cost

Desktop headless measurements using the actual arena assets:

| Quantity | Original | Rejected dense candidate | Revised axial candidate |
| --- | ---: | ---: | ---: |
| Six deformable mesh vertices | 5,418 | 50,253 | 13,447 |
| Six deformable mesh triangles | 3,352 | 84,392 | 13,880 |
| Maximum sampled vertical-cord dent for a central 50mm patch | 11.337mm | 46.824mm | 49.761mm |
| Maximum sampled horizontal-cord dent for the same patch | 0mm | 49.731mm | 49.731mm |
| Maximum sampled tape dent for a 50mm top patch | 0mm | 49.739mm | 49.747mm |

The revised candidate reduces submitted vertices by 73.2% and triangles by 83.6% against the rejected candidate without reducing cross-section detail or deformation resolution. It remains above roughly 10k vertices because it preserves the authored caps, smooth normals, and UV seams. First initialization measured approximately 298–317ms desktop, and cached reuse 1.7–1.9ms; the dense candidate required 434ms/2.6ms. A regression caps the revised geometry at 20k triangles/15k vertices.

Tests also compare the *actual linearly interpolated triangles* at every triangle centroid against the physical displacement field. Maximum errors for the controlled 50mm dents are 0.026mm on vertical cords, 0.072mm on horizontal cords, and 1.014mm on the top tape. All are below the 1.333mm RGBA8 channel step. This verifies more than just reaching the peak dent at a vertex.

The first dense candidate is **rejected for deployment**. Parent-reported measurements on the same PICO, 2× rendering and telemetry disabled, showed:

| Scene/metric | Original | Rejected dense candidate |
| --- | ---: | ---: |
| Net scene GPU mean/p95 | 6.76/7.22ms | 9.92/10.12ms |
| Idle GPU mean | 5.78ms | 8.93ms |
| Sweep FPS range | 89–90 | 77–90 (mean87.7) |
| Sweep GPU p95 | 7.46ms | 13.61ms |

The rejected APK SHA-256 is `2a88d20aa4bf5e20ba9bbb5eb1dfe9a8d0ea3c1c50befff50701555543b30cce`. The revised axial/shader candidate is ready for the same-device comparison; its headset GPU cost and sustained 90FPS remain unverified here. Headless tests establish numerical/geometry fidelity, not perceived visual quality or final headset performance.

## Contact findings

A genuine fallback CCD failure was reproduced with a ball centered at `(-0.04, 0.84, 0.13)m`, moving to `(0.014, 0.84, 0.13)m` at `(10,0,0)m/s`. The old 16-point nearest sample landed on the outgoing side, so the fallback treated the approaching ball as separating and returned `touched=false`, unchanged velocity, and an outgoing position.

The fallback now uses the same bounded minimum refinement and first incident overlap search as the native solver, including incident-side normal selection and downward top-tape handling. Both backends now return `touched=true`, position `(-0.0215,0.84,0.13)m`, and `vx = −0.086957m/s` for that fixture. The existing impulse law is unchanged.

The scoring-only margin is deliberate and remains unchanged. For example, a horizontal ball whose center crosses 23mm above the tape is within `BALL_RADIUS + 6mm` but does not physically overlap the 20mm ball radius. It reports a touch and a small net dent while preserving its flight. At 28mm above the tape it is a clear miss. A scoring signal alone therefore does not prove that a physical reflection should occur.

Controlled repeated-contact tests isolate normal net impacts from gravity and table interactions. They run the cloth at 180Hz, the ball at substeps no larger than 1ms, both incident sides, and speeds 0.5, 2, 7, 15, 28, and 42m/s. Every case produced a physical impulse and zero full cloth pass-throughs. Both backends produced numerically identical matrices:

| Incident speed | Physical responses | Scoring-only samples | Peak cloth depth |
| ---: | ---: | ---: | ---: |
| 0.5m/s | 1 | 49 | 19.949mm |
| 2m/s | 1 | 18 | 11.101mm |
| 7m/s | 1 | 0 | 17.131mm |
| 15m/s | 1 | 1 | 22.915mm |
| 28m/s | 1 | 0 | 29.855mm |
| 42m/s | 1 | 1 | 36.698mm |

Counts above are raw substep observations, before the existing 90ms sound/scoring episode cooldown. The matrix does not establish behavior for every oblique trajectory, rapidly moving cloth, paddle contact, or tracking condition. A separate 42m/s downward tape regression passes in both backends.

## Diagnostics interface

`SoftNet.diagnostic_snapshot()` returns a coarse snapshot without enabling the compatibility particle mirror:

- `backend`, `sleeping`, `contact_samples`, `contact_events`.
- `max_particle_displacement_m`, `max_particle_depth_m`.
- `uploaded_texture_depth_m`, `texture_dirty`, `texture_updates`.
- `mesh_count`, `mesh_vertices`, `mesh_triangles`, `quantization_step_m`.

When `PhysicsTelemetry.enabled()` is true, an accepted net contact episode records `net_contact_diagnostics` with these fields plus world-space `contact_position` and `impact_speed`. The existing 90ms episode cooldown limits this diagnostic event volume. Disabled telemetry does not allocate a diagnostic dictionary or copy particle state during contacts.

Contact diagnostics run at the contact stage, before the next rendered texture upload; `texture_dirty=true` therefore explains a current-particle/uploaded-texture difference at that instant. The native ball's chronological contact events already expose incoming/outgoing velocities for distinguishing an impulse from a scoring-only clip. The snapshot adds deformation and visual-upload evidence rather than duplicating those ball events.

## Regressions

Run serially, with the rebuilt native extension:

```sh
PINGPONG_PHYSICS=native godot --headless --xr-mode off --path . --script res://tests/net_render_test.gd -- --no-debug-log
PINGPONG_PHYSICS=native godot --headless --xr-mode off --path . --script res://tests/net_contact_test.gd -- --no-debug-log
PINGPONG_PHYSICS=gdscript godot --headless --xr-mode off --path . --script res://tests/net_render_test.gd -- --no-debug-log
PINGPONG_PHYSICS=gdscript godot --headless --xr-mode off --path . --script res://tests/net_contact_test.gd -- --no-debug-log
```

The revised render suite passes 38 checks in each mode; the contact suite passes 67 checks in native mode (also exercising fallback) and 33 in fallback mode, for 176 targeted checks with zero functional failures. Coverage includes source mesh immutability, preserved bounds, repeated installation, shared cache/shader identity, exact affine transform updates, the headset geometry budget, actual triangle interpolation fidelity, both kinds of cord deformation, tape deformation, texture range/alignment, and quantization. Full strict-debug regression and headset performance verification remain with the parent task.
