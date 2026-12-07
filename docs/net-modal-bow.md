# Single-Mode Bowed Soft Net

The deformable soft net uses a signed local bow mode instead of per-particle gravity and iterative distance constraints. This produces a smooth, strongly damped local deflection without propagating surface ripples or alternating multi-lobe waves when viewed from above. This design is an explicit shape approximation rather than full fabric simulation.

## Shape & Recovery Dynamics

- **State Variables**: Only normal bow depth `a` and depth velocity `v` evolve dynamically; contact location sets lateral center `zc`. Width radius is `0.36 m`, tapering cleanly near the posts to keep side bindings fixed at zero.
- **Spatial Profile**: Normalized lateral distance `u = abs(z - zc) / radius` clamped to `[0, 1]` with weight `(1 - u²)²`, guaranteeing zero first derivatives at peak and boundaries and a single same-sign lobe per cross-section.
- **Height Uniformity**: Bow depth is uniform vertically (`Y`/`Z` coordinates stay fixed so vertical cords remain straight), requiring no vertical cord subdivision while subdividing horizontal spans at 90 mm intervals for a smooth visible curve.
- **Analytical Critical Damping**: Uses `omega = 22 / s`:
  `c = v + omega * a`, `a' = (a + c * dt) * exp(-omega * dt)`, `v' = (v - omega * c * dt) * exp(-omega * dt)`.
  Values below `1 µm` and `0.05 mm/s` snap cleanly to zero with zero overshoot/oscillation across zero.
- **Contact Clamping**: Same-direction impacts raise depth to the requested magnitude without cumulative pumping (clamped to `±170 mm`). Opposite-direction impacts replace the active bow rather than superimposing opposing lobes. Normal impulse speed is bounded to `±2 m/s`.

## Preserved Contact Semantics

`RustSoftNet` maintains the `21 × 7` sample layout for displacement-texture and explicit debug compatibility without solving 744 distance constraints between particles. Swept minimum-distance ball refinement, initial entry overlap search, top-tape downward sweeps, scoring net-cord margins, contact cooldowns, and dead-net restitution/friction/contact mass remain intact. Sleep/wake state persists and wakes automatically on incoming ball/paddle sweeps.

## Lighting & Guarded Backface Culling

Default net rendering selects `vertex_lighting + diffuse_lambert + specular_disabled` while keeping displacement-texture sampling in the vertex stage and writing roughness in vertex attributes (fragment outputs albedo only). All six dynamic net components share cached shaders without per-frame material creation.

Backface culling enables only when `StaticMeshCulling.can_cull_back()` proves the pre-subdivision **source mesh** is closed, manifold, and outward-wound; results are cached per instance, and X-axis bow shear (`det(J) = 1`) preserves orientation. Unverified/open meshes remain double-sided.

`configure_rendering(vertex_lighting, guarded_culling)` selects among four cached variants:

| Vertex Lighting | Guarded Culling | Resulting Mode |
| --- | --- | --- |
| `false` | `false` | Double-sided PBR baseline matching original `DISPLACEMENT_SHADER` |
| `false` | `true` | PBR with guarded backface culling |
| `true` | `false` | Vertex diffuse, no specular, double-sided |
| `true` | `true` | **Default**: vertex diffuse, no specular, guarded backface culling |

`PERF_NET_RENDER` logs the active configuration and culled component count during device probe runs.

## Cost Bounds & Verification

Each physics update evaluates a fixed 147-sample projection and one exponential decay (updating 21 weights only when `zc` moves), eliminating `744 × 8` constraint iterations. Rust substeps and GDScript modal updates perform zero heap/`Array`/`Dictionary` allocations; the `21 × 7` RGBA8 displacement texture retains existing sleep/dirty gating.

```sh
python3 scripts/build_native_physics.py linux --test
python3 tests/run_tests.py --suite native_soft_net_test --suite soft_net_test --suite net_contact_test --suite net_render_test
CARGO_HOME="$PWD/.cargo-cache" cargo bench --locked --manifest-path rust/Cargo.toml -p pingpong_core --bench physics -- soft_net --sample-size 20 --measurement-time 2
```
