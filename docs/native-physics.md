# Native physics builds

Godot 4.7 uses the Rust `pingpong_core` physics library through `godot = 0.5.5` with the `api-4-7` feature. Core vectors and flight/contact calculations use `glam::DVec3` and `f64`; the soft-net solver retains `f32` intermediates where needed to match the GDScript mesh behavior. Conversion to Godot's standard `Vector3` happens at the extension boundary. The native ball and trajectory solver use flight steps no longer than 1 ms and share continuous table geometry.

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

`NativePhysics.kernel()` lazily instantiates `PingPongPhysics` and returns a `Variant`, or null when unavailable. `NativePhysics.available()` is the shared feature probe. The game falls back to the original GDScript code when the library has not been built.

The packaged default profile is `res://physics_profiles/measured-v1.json`, which uses the measurement-derived tables documented in [physics-measurements.md](physics-measurements.md). `physics_profiles/default-v1.json` remains the pre-measurement gameplay baseline for calibration comparison.

Set `PINGPONG_PHYSICS=gdscript` or the project setting `pingpong/physics/backend="gdscript"` to explicitly choose the fallback. `NativePhysics.ball_backend()` reads `PINGPONG_BALL_BACKEND`, then `pingpong/physics/ball_backend`, and accepts `native`, `flight` or `jolt` (default `native`); these stage switches let the live ball path be compared independently. The same validated profile is used by both backends. The fallback preserves its legacy trajectory simulation cadence, while Rust uses the finer shared flight step; small trajectory differences between modes are expected.

Profile priority, from lowest to highest:

1. Exact defaults from `GameConstants`.
2. `res://physics_profiles/measured-v1.json`.
3. The project setting `pingpong/physics/profile_path`.
4. A `user://physics_selection.json` object, for example `{"profile":"user://physics_profiles/custom.json"}`.
5. The `PINGPONG_PHYSICS_PROFILE` environment variable.

Profile JSON may omit fields, which receive defaults. Optional `table_speed_points`, `table_restitution_values` and `table_friction_values` arrays define interpolated coefficients against normal impact speed; all three default to empty, preserving the scalar coefficients. Nonempty arrays must have matching lengths.

Optional `aero_tables` stores the Sony AI measured aerodynamic model: `drag_rows` contain `speed`, `spin_points` and `cd_values`; `magnus_rows` contain `speed` and the piecewise `m1/s/omega_b/a/b/c` coefficients. When present, both native and fallback paths evaluate `CD(Re, Sp)` and `CM(v, |omega|)` directly and ignore the legacy one-dimensional `drag_speed_*` / `magnus_*` fallback fields. Drag rows are linearly interpolated in speed and extrapolated from 17.5 to 30 m/s; Magnus rows are clipped to their measured 2.0–17.0 m/s range.

Rubber presets may additionally contain optional `restitution_slope_per_m_s` and `spin_damping`. The former selects the measured linear law `e = e0 + slope * |vn|` instead of the legacy exponential decay; the latter multiplies the ball spin component normal to the contact surface. Omitting either field preserves the old behavior.

A profile must use schema version 1, finite physical coefficients, strictly increasing nonnegative speed points, and equally sized speed/value arrays. Invalid or missing selected profiles keep the last valid/default profile. `NativePhysics.load_profile(path)` explicitly reloads atomically; `profile_json()` returns the effective complete profile for the native live ball. Preset rubbers are shared by the AI, paddle UI and contact solver.

## Live ball and net ownership

The default `native` ball backend keeps Godot's `PingPongBall` node and its existing signals, but freezes its Jolt body and clears its collision mask. Once per 180 Hz physics tick, GDScript supplies the ball state, held-bat poses and **commanded** linear/angular velocities, rubber profiles and native cloth handles. Rust advances at substeps no longer than 1 ms and returns the final state plus accepted contacts. Paddle point velocity uses angular motion around the actual centre of mass. Target-pose reconciliation is not counted as bat speed; counting it previously doubled an AI stroke's impulse.

The kernel sweeps the ball against the rounded table box, finite flat blade cylinders, grip boxes, floor and rigid net posts. Top-surface contacts, rim/side contacts, rubber contacts and grip contacts have separate responses and events. Contact episodes require separation before rearming; alternating paddles can still hit in quick succession. The current arena has visual-only walls and no table-leg colliders, matching the original room collision setup. Collider dimensions match this arena and the paddle constants; a new arena with different collision geometry needs corresponding kernel input support.

Cloth state stays in `RustSoftNet`: 147 particles, 744 constraints, eight solver iterations. Ball contacts share the same substep loop without GDScript callbacks, transfer momentum to the cloth and update ball velocity/spin. GDScript retains wake/sleep policy, gameplay signals and once-per-render-frame displacement-texture submission. Particle arrays are copied only when a debug consumer explicitly accesses them. Tests preserve baseline particle arithmetic and Godot texture byte quantization.

Use `PINGPONG_BALL_BACKEND=flight` to keep Jolt contacts while Rust supplies flight forces; `jolt` keeps both live integration and contacts in Jolt while native prediction/net remain selectable. `PINGPONG_PHYSICS=gdscript` chooses the complete fallback. The fallback updates table materials from the shared profile once per physics tick; impact-speed curves are therefore sampled at tick cadence in Jolt, while native contacts sample them at the actual time of impact.

## Complete regression and desktop performance

```sh
python3 tests/run_tests.py --backend all
python3 tests/run_tests.py --backend native --fps 72 90 120 --suite physics_test --suite hit_lab --suite ai_test
PINGPONG_PHYSICS=native godot --headless --xr-mode off --path . --script tests/native_performance_probe.gd
PINGPONG_PHYSICS=gdscript godot --headless --xr-mode off --path . --script tests/native_performance_probe.gd
```

The Python runner checks engine diagnostics as well as positive nonempty check counts. It writes suite logs under `tests/results`. The performance probe warms each operation and records mean/p50/p95/p99 microseconds for stroke solving, return-window prediction and an awake net step in separate backend processes. Results include backend, Godot version and physics rate. The measured desktop timings, passed checks and platform coverage are recorded in [native-physics-validation.md](native-physics-validation.md). These desktop timings do not establish a headset frame budget; use the opt-in device telemetry described in [physics-calibration.md](physics-calibration.md) to validate PICO/Quest tracking, latency and timing distributions.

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

`rubber_contact_detailed` returns contact metadata as well as velocity and spin. `table_coefficients(normal_speed, &profile)` supplies the shared scalar/curve table law. `solve_stroke_limited` bounds every candidate bat velocity by the AI's available movement speed, preventing a plan that its paddle cannot execute. `PhysicsProfile` and `RubberProfile` are public serde types; `PhysicsProfile::from_json` validates input before returning it. The native `PingPongPhysics` RefCounted class owns the effective profile and exposes contact laws, predictions, return windows, shot search, serve candidates and the batched coarse/refined stroke solve. Serve selection and shot variation retain GDScript's RNG so random state remains owned by gameplay. `RustBallKernel` and `RustSoftNet` are separate classes to keep their persistent state and bindings independent.

Run the native-required Godot integration suite after building (it fails if the extension is unavailable):

```sh
godot --headless --xr-mode off --path . --script tests/native_physics_test.gd
```

It covers class registration, profile loading/rejection, exact contact defaults, hot loading, prediction and searches, batched stroke solving, RNG behavior and the explicit GDScript fallback. The Rust core also checks that a solved stroke lands at the same point/time through the live ball kernel and the predictor.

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
