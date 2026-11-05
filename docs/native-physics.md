# Native physics builds

Godot 4.7 uses the Rust `pingpong_core` physics library through `godot = 0.5.5` with the `api-4-7` feature. Core vectors and flight/contact calculations use `glam::DVec3` and `f64`; the soft-net solver retains `f32` mesh-facing intermediates where needed to match Godot texture quantization. Conversion to Godot's standard `Vector3` happens at the extension boundary. The native ball and trajectory solver use flight steps no longer than 1 ms and share continuous table geometry.

Install Python 3 and Rust **1.94.0** through rustup. The checked-in `rust/rust-toolchain.toml` selects this compiler, and `rust/Cargo.lock` pins dependency versions. Cargo's download cache defaults to the project-local `.cargo-cache`; build products are placed under `rust/target`. Neither is committed or exported.

From the repository root:

```sh
python3 scripts/build_native_physics.py linux --test
```

This builds a release extension and copies the artifact to `addons/pingpong_physics/bin`, matching the checked-in GDExtension descriptor. Use `--debug` for a development build, and `--arch arm64` on a Linux ARM64 host. Native builds use the matching host system linker. Cross-compiling Linux ARM64 requires a configured target linker and sysroot.

On Windows, run from a Visual Studio Developer PowerShell with the MSVC C++ tools installed:

```powershell
py -3 scripts/build_native_physics.py windows --arch x86_64 --test
```

For a Linux-to-Windows GNU cross-build, install the MinGW linker and the `x86_64-pc-windows-gnu` rustup target, then pass `--target x86_64-pc-windows-gnu`.

For Quest/Android, install Android NDK r27 or newer and the Rust target:

```sh
rustup target add aarch64-linux-android --toolchain 1.94.0
export ANDROID_NDK_HOME=/path/to/android-ndk
python3 scripts/build_native_physics.py android --arch arm64
```

The script selects the NDK LLVM linker and Android API 26. `--ndk PATH` and `--android-api N` override those settings. Android x86_64 emulator builds use `--arch x86_64` and the `x86_64-linux-android` rustup target. Export the project with the native library present; the extension descriptor selects the platform library automatically. Profiles under `physics_profiles` must be included in export presets.

## Backend and profile selection

`NativePhysics.kernel()` lazily instantiates `PingPongPhysics`. `NativePhysics.require_runtime()` is the startup gate: it requires `PingPongPhysics`, `RustBallKernel` and `RustSoftNet`, and exits the game with an error when the library is missing. There is no GDScript physics fallback.

The packaged default profile is [measured-v5.json](../physics_profiles/measured-v5.json), which uses the measurement-derived tables documented in [physics-measurements.md](physics-measurements.md). The current results and corrections to the former v4 claims are in [physics-validation-report-2026-11-04.md](physics-validation-report-2026-11-04.md). [default-v1.json](../physics_profiles/default-v1.json) remains the pre-measurement gameplay baseline for calibration comparison.

Rust is the only physics backend. `PINGPONG_BALL_BACKEND`, `PINGPONG_PHYSICS` and the old `pingpong/physics/backend` switch no longer exist. Jolt still owns the paddle bodies used for controller tracking; the ball is a frozen transform host stepped only by `RustBallKernel`, and the net is stepped only by `RustSoftNet`.

Profile selection, from lowest to highest priority:

1. Packaged `res://physics_profiles/measured-v5.json`.
2. The project setting `pingpong/physics/profile_path`.
3. A `user://physics_selection.json` object, for example `{"profile":"user://physics_profiles/custom.json"}`.
4. The `PINGPONG_PHYSICS_PROFILE` environment variable.

Each selected profile is independently parsed and completed by the Rust parser, using the same defaults as direct Rust/CLI loads. It does not inherit omitted fields from the packaged measured profile or the UI's rubber presets. The packaged profile is required at startup; there is no fallback to gameplay constants when it is missing or invalid.

Profile JSON may omit fields, which receive defaults. Optional `table_speed_points`, `table_restitution_values` and `table_friction_values` arrays define interpolated coefficients against normal impact speed; all three default to empty, preserving the scalar coefficients. Nonempty arrays must have matching lengths.

Optional `aero_tables` stores the Sony AI aerodynamic prior: `drag_rows` contain `speed`, `spin_points` and `cd_values`; `magnus_rows` contain `speed` and the piecewise `m1/s/omega_b/a/b/c` coefficients. When present, the native core evaluates `CD(Re, Sp)` and `CM(v, |omega|)` directly and ignores the legacy one-dimensional `drag_speed_*` / `magnus_*` fields. In v5, only the 2.5/7.5 m/s drag rows are scaled, by 0.80 from AIMY training groups; 12.5/17.5 m/s rows retain the Sony prior (factor 1.00), and CM is unchanged. TT3D unknown-spin rollouts are diagnostics, not a high-speed fit. The fixed internal holdout and remaining tail errors are described in the measurement report.

Drag rows interpolate linearly in speed. If the last row is below 30 m/s, the last two rows extrapolate to 30 m/s with CD clamped to a minimum of zero, then hold that endpoint. If the table already extends to 30 m/s or above, speeds beyond its last row hold that row instead. Magnus rows hold their 2.0–17.0 m/s endpoint values outside the table. These are extrapolation policies, not evidence of measurement coverage.

The v5 table restitution curve retains low-speed anchors at 0/2 m/s, connects to the plastic-ball red regression in PMC Figure 1 at 5–10 m/s, and holds e(10)=0.7914 above 10 m/s. The published figure uses km/h; its converted law is `e=1.0002-0.02088*abs(vn_mps)`. Impacts above 10 m/s remain unvalidated.

Rubber presets may additionally contain optional `restitution_slope_per_m_s` and `spin_damping`. The former selects the measured linear law `e = e0 + slope * |vn|` instead of the legacy exponential decay; the latter multiplies the ball spin component normal to the contact surface. Omitting either field preserves the old behavior.

A profile must use schema version 1, finite physical coefficients, strictly increasing nonnegative speed points, and equally sized speed/value arrays. An invalid or missing selected override retains the packaged profile; an explicit failed reload retains the last valid profile. `NativePhysics.load_profile(path)` reloads atomically; `profile_json()` returns the effective complete profile for the native live ball, with calibration provenance retained for telemetry. Preset rubbers are shared by the AI, paddle UI and contact solver.

## Live ball and net ownership

The default `native` ball backend keeps Godot's `PingPongBall` node and its existing signals, but freezes its Jolt body and clears its collision mask. Once per 180 Hz physics tick, GDScript supplies the ball state, held-bat poses and **commanded** linear/angular velocities, rubber profiles and native cloth handles. Rust advances at substeps no longer than 1 ms and returns the final state plus accepted contacts. Paddle point velocity uses angular motion around the actual centre of mass. Target-pose reconciliation is not counted as bat speed; counting it previously doubled an AI stroke's impulse.

The kernel sweeps the ball against the rounded table box, finite flat blade cylinders, grip boxes, floor and rigid net posts. Top-surface contacts, rim/side contacts, rubber contacts and grip contacts have separate responses and events. Contact episodes require a geometric 2 mm gap from both blade and handle before rearming; the same paddle can then collide again immediately. There is no 150 ms physical cooldown. AI paddles remain solid while visible and unpaused, including recovery, preparation and point/game intermissions; gameplay phase gates scoring separately. Alternating paddles can also hit in quick succession. The current arena has visual-only walls and no table-leg colliders, matching the original room collision setup. Collider dimensions match this arena and the paddle constants; a new arena with different collision geometry needs corresponding kernel input support.

Scoring groups paddle contacts separately: `Contact.new_stroke` becomes true after at least 14 cm of surface clearance from both blade and grip (unless the same face overtakes a still-receding ball within 140 ms of the initial strike), a different bat contact, or an intervening table/floor/net/post contact. Continuous brushing and accelerating follow-through catch-up still receive every physical impulse after the 2 mm physical rearm, while only the first event increments the rally hit ID and reaches the match double-hit rule. The match has no global time-based hit lock; a genuinely separated second stroke against a returning or popped-up ball is still a fault. The 14 cm / 140 ms receding-ball stroke grouping is a gameplay heuristic verified against the recorded PICO follow-through and true second-hit fixtures, rather than a change to rubber physics. Ball resets clear all stroke latches.

Cloth state stays in `RustSoftNet`: 147 particles, 744 constraints, eight solver iterations. Ball contacts share the same substep loop without GDScript callbacks, transfer momentum to the cloth and update ball velocity/spin. GDScript retains wake/sleep policy, gameplay signals and once-per-render-frame displacement-texture submission. Particle arrays are copied only when a debug consumer explicitly accesses them. Tests preserve baseline particle arithmetic and Godot texture byte quantization.

All live ball contacts, flight forces, prediction and cloth response run through Rust. There is no Jolt ball contact path; table materials no longer need per-tick profile updates because Jolt never resolves the ball.

## Complete regression and desktop performance

```sh
python3 tests/run_tests.py
python3 tests/run_tests.py --fps 72 90 120 --suite physics_test --suite hit_lab --suite ai_test
godot --headless --xr-mode off --path . --script tests/native_performance_probe.gd
```

The Python runner checks engine diagnostics as well as positive nonempty check counts. It writes suite logs under `tests/results`. The performance probe warms each operation and records mean/p50/p95/p99 microseconds for stroke solving (including all six AI tiers), streaming interception, a four-candidate serve-search step, return-window prediction and an awake net step. Results include backend, Godot version and physics rate. The earlier backend migration timings and platform coverage are retained as a historical record in [native-physics-validation.md](native-physics-validation.md); they do not establish v5 performance. Use current logs and the commands above for the active profile, and the opt-in device telemetry described in [physics-calibration.md](physics-calibration.md) to validate PICO/Quest tracking, latency and timing distributions. Desktop timings do not establish a headset frame budget.

The Windows [build_pico_apk.ps1](../tools/build_pico_apk.ps1) and Linux [build_pico_apk.sh](../tools/build_pico_apk.sh) pipelines build the host extension and Android ARM64 extension before exporting and signing. Supply `-AndroidNdk`/`ANDROID_NDK_HOME` or `--android-ndk`, and install the Rust targets with the pinned toolchain. A missing native toolchain/library fails the build rather than silently producing a fallback release. The Android ARM64 library and signed PICO APK have been produced on Linux; the Windows/MSVC path and on-device PICO acceptance still require those SDKs and hardware. See [apk-build.md](apk-build.md) for the separate Windows and Linux steps.

## Public core entry points

```rust
pub fn air_acceleration(v: DVec3, spin: DVec3, profile: &PhysicsProfile) -> DVec3;
pub fn aero_coefficients(v: DVec3, spin: DVec3, profile: &PhysicsProfile) -> (f64, f64);
pub fn drag_cd(speed: f64, spin: DVec3, tables: &AeroTables) -> f64;
pub fn magnus_cm(speed: f64, spin: DVec3, tables: &AeroTables) -> f64;
pub fn table_bounce(v: DVec3, spin: DVec3, profile: &PhysicsProfile) -> (DVec3, DVec3);
pub fn rubber_contact(normal: DVec3, incoming: DVec3, spin: DVec3,
    paddle_v: DVec3, rubber: &RubberProfile, profile: &PhysicsProfile) -> (DVec3, DVec3);
pub fn rubber_normal_restitution(rubber: &RubberProfile, speed: f64,
    profile: &PhysicsProfile) -> f64;
pub fn integrate_flight(position: DVec3, velocity: DVec3, spin: DVec3,
    dt: f64, profile: &PhysicsProfile) -> (DVec3, DVec3, DVec3);
```

`rubber_contact_detailed` returns contact metadata as well as velocity and spin. `table_coefficients(normal_speed, &profile)` supplies the shared scalar/curve table law. `solve_stroke_limited` bounds every candidate bat velocity by the AI's available movement speed, preventing a plan that its paddle cannot execute. `PhysicsProfile` and `RubberProfile` are public serde types; `PhysicsProfile::from_json` validates input before returning it. The native `PingPongPhysics` RefCounted class owns the effective profile and exposes contact laws, predictions, return windows, shot search, serve candidates and the batched coarse/refined stroke solve. The six-tier AI uses the separate allocation-free planner in `physics_core::ai`: persistent scalar/vector getters expose an intercept sample and a physically validated stroke, while `ServeSearch` evaluates at most four candidates per tick during the toss. Successful profile loads increment `NativePhysics.profile_revision` so persistent AI kernels resynchronize only on a reload. Tactics and serve randomization retain GDScript's RNG so random state remains owned by gameplay. See [AI planning](ai.md) for the tier policies and limits. `RustBallKernel` and `RustSoftNet` are separate classes to keep their persistent state and bindings independent.

`ai::solve_styled` adds bounded clearance, pace and spin objectives without changing the physical contact law. Its final coordinate correction stage evaluates at most 16 additional candidates and accepts only strictly better legal results; `StrokePlan::local_evaluations` records that budget for regression tests. `ai_solve_styled` exposes the same scalar inputs through the Godot bridge, while `ai_solve` retains its existing signature. The pre-impact table-clearance check covers the motion driver's complete constant-velocity entry of up to 35 ms, with an 18 mm safety margin. This rejects upward brushes whose longer backswing would be clipped by the live table guard, changing their actual contact velocity. Initial interception penalizes low contact heights continuously below 0.96 m so short serves can be played before their low descending tail; the 0.85 m search floor is unchanged. Allocation tests include the styled/refined path. Per-stroke uncertainty and the invisible shoulder/elbow/wrist planner remain on the gameplay side; they change paddle commands and never bypass live collisions.

Run the native-required Godot integration suite after building (it fails if the extension is unavailable):

```sh
godot --headless --xr-mode off --path . --script tests/native_physics_test.gd
```

It covers class registration, profile loading/rejection, exact contact defaults, hot loading, prediction and searches, batched stroke solving and RNG behavior. The Rust core also checks that a solved stroke lands at the same point/time through the live ball kernel and the predictor.

Run core and calibration tests without Godot:

```sh
CARGO_HOME="$PWD/.cargo-cache" cargo test --locked --manifest-path rust/Cargo.toml --workspace
```

Property tests exercise finite outputs, speed/spin caps, passive contact energy and high-speed swept table collisions across randomized inputs. Criterion benchmarks cover flight/contact kernels, return windows, the batched stroke solver and active soft-net/contact work:

```sh
CARGO_HOME="$PWD/.cargo-cache" cargo bench --locked --manifest-path rust/Cargo.toml -p pingpong_core --bench physics -- --save-baseline main
# After a change, compare against the saved baseline:
CARGO_HOME="$PWD/.cargo-cache" cargo bench --locked --manifest-path rust/Cargo.toml -p pingpong_core --bench physics -- --baseline main
```
