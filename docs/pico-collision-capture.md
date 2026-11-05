# PICO paddle collision capture

Collision capture is opt-in and intended for interactive reproduction of paddle misses and unexpected departure directions. It records simulation observations; controller tracking accuracy still needs external ground truth. Disable it for MSAA and frame-time A/B measurements because JSON serialization and disk writes add work.

## Enable and collect

Build and install the [interactive diagnostic APK](apk-build.md#51-实机诊断包) with `--diagnostics` (Linux) or `-Diagnostics` (Windows). It enables `physics/telemetry/enabled` and `physics/telemetry/collision_capture`, keeps normal graphics and live input, and ignores old performance overrides. The package is `com.miragevr.debug_tt`; Android JSONL is written to `/sdcard/Android/data/com.miragevr.debug_tt/files/physics_telemetry`. The desktop destination remains `user://physics_telemetry`.

```bash
adb -s DEVICE_SERIAL shell am start -n com.miragevr.debug_tt/com.godot.game.GodotAppLauncher
# Reproduce the issue, then collect the sessions.
adb -s DEVICE_SERIAL pull /sdcard/Android/data/com.miragevr.debug_tt/files/physics_telemetry tests/results/pico-human-collisions/
```

Verify the `PHYSICS_BACKEND` startup record reports `native_available=true` and `ball_backend=rust`. The ordinary release APK disables detailed capture. Historical captures and collector commands targeting `com.miragevr.tt` refer to the former shared package; the [interactive fixture](../tests/fixtures/performance/pico-collision-capture.json) remains useful for desktop and historical workflows.

A `collision_tick` is emitted only while the ball begins within 0.45 m plus one ball tick's travel of a paddle blade center. Disabled paddles still participate in this proximity check and appear in tracking snapshots. No detailed clocks, transforms, counters or JSON records are collected when the capture setting is false.

Use short groups of gestures and record their wall-clock times or identify the incident in a screen recording:

1. Hold the bat still and receive a slow central hit, separately on each rubber face.
2. Move the bat straight through the ball with little wrist rotation.
3. Repeat with translation plus wrist rotation, then try a slow tangential brush.
4. Compare central hits with rim and handle passes.
5. Record quick second contacts by the same bat separately. Current physics rearms after geometric separation; older captures may contain the removed 150 ms physical cooldown.

Do not change restitution, spin, grip geometry or tracking gains between the first captures; those changes would obscure the source of the discrepancy.

## Analyze

The analyzer uses only Python's standard library:

```bash
python3 tools/analyze_pico_collisions.py path/to/capture.jsonl --output path/to/collision-report.json
python3 tools/analyze_pico_collisions.py first.jsonl second.jsonl --include-ai
```

By default it evaluates human paddles. It reports sample counts, p50/p95/p99/max pose gaps, pose ages, contact point velocity errors, rubber velocity/spin/direction residuals, and incidents with original source line and physics frame.

For contact-free ticks it independently reconstructs the 1 ms flight integration. The reconstructed endpoint must agree with native output within 0.1 mm before geometric miss classification. Cylinder and handle SDFs are evaluated with at most 0.5 mm relative surface travel between samples; entry is bisected. A candidate requires more than 1 mm penetration and more than 0.05 m/s approach. Near tangencies remain uncertain. A tick containing any net or rigid impulse is excluded from miss classification because its free path changed; accepted paddle contacts in those ticks still receive velocity and contact-law residual checks.

| Classification | Evidence |
| --- | --- |
| `disabled_paddle_snapshot_overlap` | The ball overlaps the disabled paddle's captured physical geometry by more than 1 mm. This establishes an intangible paddle at that instant; disabled motion is unavailable for swept reconstruction. |
| `ccd_miss_candidate` | Deep independent intersection, allowed native sweeps, no native blade or handle candidate. |
| `approach_filter_miss_candidate` | Deep approaching intersection and a native candidate rejected as separating. |
| `cooldown_suppressed_intersection` | Deep independent intersection; all queries skipped by the existing same-bat cooldown. |
| `episode_suppressed_intersection` | Deep independent intersection; all queries skipped by the ongoing contact episode. |
| `geometric_intersection_needs_replay` | Deep intersection but diagnostic counters do not resolve which path excluded it. |
| `visual_snapshot_overlap_only` | The captured visual pose overlaps the ball path, while the physical motion has clear separation. This is a pose-snapshot discrepancy, not reconstruction of what the display showed. |
| `grazing_or_separating_overlap` | Shallow/tangent overlap or insufficient approaching motion; not promoted to a deep miss. |
| `contact_point_velocity_mismatch` | Recorded contact point velocity differs from the velocity at the interpolated contact-time COM by more than 0.001 m/s. |
| `rubber_law_mismatch` | Recorded outgoing velocity differs from the independently evaluated configured rubber law by more than 0.001 m/s. |

Current physics rearms physical contact after 2 mm clearance from both blade and grip, while scoring requires 6 cm clear separation or another intervening collider contact. Continuous contacts retain physical responses and telemetry but increment scoring only once; no time cooldown suppresses a true rapid separated second hit. Historical cooldown exclusions identify the old 150 ms collision skip; current physics uses geometric contact episodes and retains the cooldown diagnostic fields as zero for trace compatibility. Episode exclusions prevent duplicate impulses until the bat and ball separate. The independent rubber calculation supports both legacy exponential restitution and measured linear restitution with normal spin damping. Small residuals establish consistency with the configured model; they do not establish that controller orientation or rubber parameters match a player's intention.

## Trace schema

The existing JSONL envelope remains schema version 1: `event`, `monotonic_us`, `data`. Positions are world meters, Y up; velocities are m/s; spins/angular velocities are rad/s; quaternion arrays use XYZW.

`collision_profile` precedes the first captured tick and each profile change. It contains `profile_json`, ball/blade dimensions, capture radius, quaternion order and replay scope. Cloth particle state is deliberately excluded.

`collision_tick.data` contains:

- `sample_us`, `physics_frame`, `ball_id`, `launch_id`, `trajectory_segment`, `backend`, `dt_s`, `gravity_scale`, `profile_id`.
- `ball_before`: center position, linear velocity and spin actually passed to the kernel.
- `paddle_motions`: exact native kinematic inputs: id, start/end origin and rotation, COM velocity, angular velocity, initial world COM, and both rubber profiles. Rotation values are converted from Godot Quaternion to XYZW arrays only for JSON serialization.
- `tracking`: each valid paddle, including disabled paddles. Includes physical, target, visual, solver-start and solver-reconciled poses; target/visual/solver monotonic sample clocks and physics frames; measured grip/COM/engine velocities; local COM; collision enable flag; tracking errors. These clocks indicate when this application sampled/reconciled a pose, not when the XR hardware measured it.
- `kernel_result`: native final state, ordered events and net events, native tick-start clock, plus per-paddle counters. Contact events include incoming/outgoing center positions, incoming/outgoing velocity and spin, normal, contact time, contact point velocity, rubber flag and `new_stroke`. `new_stroke=false` on a paddle event means a real physical continuation of the same scoring stroke; it still changes ball motion and appears in telemetry, but does not emit another gameplay hit. The corresponding `paddle_hit` telemetry record also carries this flag. Older captures omit it.
- `gameplay_after`: the ball state and active/held/simulation flags after gameplay event dispatch.

Native per-paddle counters include `episode_at_start`, `cooldown_at_start_s`, `episode_skip_substeps`, `cooldown_skip_substeps`, `sweeps`, `blade_candidates`, `handle_candidates`, and `separating_candidates`. Counts describe substep queries, so they may exceed one per physics tick. A candidate can lose to an earlier table/other contact. Contact episode/cooldown state persists between ticks and is reset on a ball reset.

## Proven source defect and verification

The native solver previously evaluated angular contact velocity using the COM at the coarse tick's start:

```text
v_point = v_com + angular_velocity cross (contact_point - initial_com)
```

The bat's collision geometry had already moved to the contact pose. This mixed time frames. The solver now obtains local COM from the initial pose, transforms it through the interpolated contact pose, and uses that world COM in both the approach filter and impulse.

One deterministic 90 Hz regression uses a 10 m/s translating bat, 25 rad/s wrist rotation and a contact at 5.945 ms. The old point-velocity Z component was -1.405 m/s versus the correct +0.081 m/s, an error of 1.486 m/s. A second regression uses a ball velocity `(10, 0, -0.5)` with an initial 3 mm face gap; the old COM makes the real approaching hit appear separating and rejects it. Both regressions now pass. This proves a source bug capable of missed contacts and wrong impulses; it does not by itself prove that every reported device symptom had this cause.

Commands for scoped verification:

```bash
CARGO_HOME="$PWD/.cargo-cache" cargo test --locked --manifest-path rust/Cargo.toml -p pingpong_core
python3 tests/analyze_pico_collisions_test.py
XDG_CONFIG_HOME="$PWD/.godot_localappdata" XDG_DATA_HOME="$PWD/.godot_appdata" godot --headless --xr-mode off --path . --script tests/collision_capture_test.gd
```

The capture smoke needs a rebuilt host extension exposing `RustBallKernel.set_collision_capture`. It checks actual serialization, native diagnostics/contact center positions, capture clocks and proximity gating. The Python unit cases are explicitly synthetic and exercise independent geometry, tangent uncertainty, cooldown/episode separation, missing diagnostics, flight-replay mismatch, visual-only overlap, contact-time COM and normal restitution.

Scoped validation on 2026-11-03: Rust core 22 unit tests + 1 allocation check + 4 property tests passed; bridge `cargo check` passed; Python 12 tests passed; Godot capture smoke 10 checks passed without warnings/errors. An actual simulated native capture contained 1 rubber hit and 7 subsequent contact-free ticks: free-flight endpoint residual max 0.0000985 mm, rubber outgoing velocity residual 2.04e-7 m/s, direction residual 8.54e-7 degrees, point velocity residual zero. Those values validate analyzer parity on a simulated fixture, not PICO tracking accuracy or device miss rate.
