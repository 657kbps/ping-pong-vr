> 历史验证记录：本文记录 GDScript 回退删除前的测试环境与数据；当前只支持 Rust 原生后端，`--backend`、`PINGPONG_PHYSICS` 和 `PINGPONG_BALL_BACKEND` 切换已移除。现行命令见 [tests/README.md](../tests/README.md)。

# Native physics validation record

Validated on 2026-11-03, Linux x86_64, AMD Ryzen 7 9700X (8 cores / 16 logical CPUs), Godot 4.7.2 Fedora with Jolt and 180 Hz physics. Both the distro toolchain and the project-local stable toolchain used by the Android builder are Rust 1.99.1; the repository selects Rust 1.94.0 for rustup builds, but that exact compiler remains untested. Dependencies are locked in `rust/Cargo.lock`. Subsequent wireless PICO validation is recorded below and in the [device report](pico-device-validation-2026-11-03.md).

## Functional validation

- `cargo test --locked --manifest-path rust/Cargo.toml --workspace`: **38 tests passed**, plus successful doc-test targets. This includes 11 calibration CLI/recovery tests, 22 core unit tests, one allocation test and four property tests with 128 randomized cases each. Two new regressions cover contact-time paddle COM velocity and the legacy false separating-contact rejection.
- `python3 tests/run_tests.py --backend all`: **33 Godot suite runs, 2254 checks** in the extended final log set. Native: 18 suites / 1183 checks. GDScript: 15 suites / 1071 checks. An initial full pass had a test-local shadow warning and a transient Jolt job-limit warning; affected contact suites were rerun in isolation after renaming the variable. All final suite logs have zero failures, zero engine warnings/script errors. The native registration/profile suite always runs first and requires all three extension classes, preventing silent fallback. New suites cover actual net mesh interpolation/cache/affine transforms, scoring-only grazes versus physical net responses, and opt-in native collision capture.
- The following render-rate and staged-mode numbers are from the initial desktop baseline, before the subsequent PICO contact/render fixes.
- Native physics, Hit Lab, AI, soft-net and required-extension suites at **72 and 120 FPS**: 984 additional checks passed. The 90 FPS cases are included in the complete run. Physics remains configured at 180 Hz; these FPS settings exercise different render/physics scheduling.
- The staged `PINGPONG_BALL_BACKEND=flight` and `jolt` modes each passed the native smoke, physics and Hit Lab suites: 282 checks per mode.
- A steep near-net ball contacts cloth and table within one 180 Hz tick. The dedicated native ball suite checks that the net event reaches gameplay before the table event, one legal bounce is recorded, state stays finite and telemetry splits the contact trajectory.
- Disturbed cloth particles/velocities match GDScript exactly for 270 steps across 90/180/360 Hz test cases. Godot displacement texture bytes, transformed supports, edited particle state/masses, reset, sleep/wake and contact cooldown behavior are covered.
- The allocation counter observes zero allocations during 180 core net steps including ball contact, paddle contact and displacement-byte generation after construction. This excludes Godot's returned array/byte buffers and the ball kernel's event vectors.
- Profiles are validated before replacement; malformed schemas and invalid curves preserve the last valid profile. Tests exercise native/fallback profile selection, table impact-speed curves, bounded AI strokes and deterministic GDScript-owned RNG.

Run these checks from the repository root:

```sh
python3 scripts/build_native_physics.py linux --test
CARGO_HOME="$PWD/.cargo-cache" cargo test --locked --manifest-path rust/Cargo.toml --workspace
python3 tests/run_tests.py --backend all
python3 tests/run_tests.py --backend native --fps 72 120 --suite physics_test --suite hit_lab --suite ai_test --suite soft_net_test
PINGPONG_BALL_BACKEND=flight python3 tests/run_tests.py --backend native --suite physics_test --suite hit_lab
PINGPONG_BALL_BACKEND=jolt python3 tests/run_tests.py --backend native --suite physics_test --suite hit_lab
```

Suite logs are local generated artifacts under `tests/results`. Explicit stage modes receive distinct log suffixes.

## Desktop A/B measurements

The headless Godot probe warms up ten calls, measures 200 stroke solves and 500 calls for each other operation, and records microseconds per operation. Both processes use the same fixture, difficulty, coefficients and 180 Hz net step; particle debug mirroring is disabled. The native trajectory integration uses finer steps than the retained GDScript predictor, so this compares the actual shipped backends rather than equal-resolution loops.

| Operation | GDScript mean | Rust mean | GDScript p95 | Rust p95 | Mean speedup |
| --- | ---: | ---: | ---: | ---: | ---: |
| AI stroke search | 8897.665 µs | 2682.995 µs | 9057 µs | 2694 µs | 3.32× |
| Return window | 453.150 µs | 79.058 µs | 460 µs | 80 µs | 5.73× |
| Awake net step | 536.116 µs | 60.780 µs | 540 µs | 62 µs | 8.82× |

```sh
PINGPONG_PHYSICS=native godot --headless --xr-mode off --path . --script tests/native_performance_probe.gd
PINGPONG_PHYSICS=gdscript godot --headless --xr-mode off --path . --script tests/native_performance_probe.gd
```

The probe writes machine-readable results under `tests/results/native-performance-<backend>.json`. These are desktop measurements of the implemented paths, not proof of PICO performance or the earlier estimated timing targets.

Criterion also executes eight core workloads: air acceleration, flight, table response, rubber response, return-window search, stroke search, active cloth step and swept cloth contact. The contact fixture asserts an actual hit before measuring. A short baseline run (10 samples, 0.1 s warmup, 0.2 s measurement) is suitable for a smoke measurement; use Criterion's normal longer defaults for regression decisions:

```sh
CARGO_HOME="$PWD/.cargo-cache" cargo bench --locked --manifest-path rust/Cargo.toml -p pingpong_core --bench physics -- --warm-up-time 0.1 --measurement-time 0.2 --sample-size 10 --noplot --save-baseline native-v1
```

## Telemetry and calibration integration

Enabled and disabled headless telemetry smoke tests pass. A real native gameplay run produced flight samples, table/rubber contacts, prediction-versus-actual records and backend-labelled timing distributions; the calibration CLI imported the resulting JSONL and evaluated six flight segments plus three contacts against the baseline profile. Contact velocity RMS was below `1e-7 m/s`; flight position RMS was approximately 0.35–1.15 mm. The latter includes the difference between the CLI's continuum RK4 rollout and the finite-step live integrator.

Prediction and actual bounce positions now both use the ball centre; the two captured bounce errors were approximately 0.222 mm and 0.233 mm. Comparing a predicted centre with a surface contact would otherwise introduce an artificial 20 mm error. Contacts split telemetry trajectories so the CLI does not interpret an impulse as free flight.

These samples come from simulation. Synthetic parameter-recovery fixtures are explicitly labelled synthetic. Neither validates physical ball/rubber accuracy; that requires measured trajectories, ambient conditions, calibrated spin and held-out physical experiments as described in [physics-calibration.md](physics-calibration.md).

## Platform coverage

The Linux release GDExtension is built and loaded successfully. The Android ARM64 GDExtension was also compiled with NDK 28.2 (r28c), and the Linux Bash build entry produced a signed PICO APK; package/version, `arm64-v8a`, native libraries, PICO manifest metadata and v2/v3 signatures were verified. The Windows PowerShell pipeline has not been executed because no Windows/MSVC host was available. Subsequent wireless tests on a PICO A8110 running Android 10 verified installation/update, launch, native backend/profile selection, stereo scene screenshots and 90 Hz runtime metrics. Real ARM64 collision capture included 31 AI paddle contacts with independent contact-law checks; controlled human fast-swing reproduction and external tracking/latency ground truth are separate measurements. See the [PICO device report](pico-device-validation-2026-11-03.md) for the rejected dense-net candidate, optimized geometry and same-APK MSAA comparisons. Both build scripts compile the host and Android libraries and fail rather than silently producing a fallback release when a native toolchain or library is missing. See [apk-build.md](apk-build.md) for platform-specific setup and [native-physics.md](native-physics.md) for backend switches.
