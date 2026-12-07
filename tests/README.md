# Testing & Diagnostics

Execute commands from the repository root with Godot **4.7.2 stable** available on `PATH` (or passed via `--godot` / `-Godot`).

```sh
# Import assets before first run
godot --headless --xr-mode off --editor --import --path .

# Run full cross-platform regression suite (default 90 FPS pacing)
python3 tests/run_tests.py

# Run across multiple display pacing rates (physics stays fixed at 180 Hz)
python3 tests/run_tests.py --fps 72 90 120
```

On Windows, PowerShell users can run `./tests/run_tests.ps1 -Godot $godot` and `./tests/run_tests.ps1 -Godot $godot -RenderFps 72,90,120`.

Both runners verify menu flow, runtime smoke behavior, ball/paddle physics, hit-lab trajectories, six-tier AI, soft net, hall environment, audio, haptics, Cycles static batching, and dynamic lighting layers. Every suite must report a non-zero check count, zero failures, exit code `0`, and no unexpected script errors, engine errors, or warnings.

The sole engine-warning exemption is Godot 4.7.x's built-in Jolt warning during headless `--fixed-fps` runs (`Jolt Physics job system exceeded the maximum number of jobs...`, tracked upstream in [godotengine/godot#110724](https://github.com/godotengine/godot/issues/110724)). Both `run_tests.py` and `run_tests.ps1` exempt exact matches of that line while preserving raw logs and reporting ignored counts; any other `WARNING:` fails the run.

`RenderFps` / `--fps` controls display pacing while physics remains fixed at 180 Hz. Test outputs are written to `tests/results/` (gitignored, with only `.gdignore` tracked). Camera fixtures and shared test inputs live under `tests/fixtures/`.

## Rust Native Regression Suites

Build the native extension for the host platform before running the Godot regression suite:

```sh
python3 scripts/build_native_physics.py linux --test
CARGO_HOME="$PWD/.cargo-cache" cargo test --locked --manifest-path rust/Cargo.toml --workspace
python3 tests/run_tests.py
python3 tests/run_tests.py --fps 72 90 120
```

On Windows, replace the build platform with `windows --arch x86_64`. `run_tests.py` supports `--suite <name>` filtering (e.g., `--suite hit_lab --suite ai_test`) and always executes `native_physics_test` first to verify registration of `PingPongPhysics`, `RustBallKernel`, and `RustSoftNet`. Missing native binaries fail immediately.

Native tests cover shared profile parameters, batch trajectory/shot solving, profile hot-reloading, soft-net state and sleep thresholds, zero-allocation inner loops, mesh numerical consistency, and displacement texture quantization.

All ball, paddle-contact, and AI suites run on the Rust physics kernel (substeps ≤ 1 ms), while Jolt handles only paddle rigid bodies and controller tracking. Dedicated regressions also verify event ordering when a ball contacts the net and table within the same physics step. See [Native Physics Builds](../docs/native-physics.md), [Physics Calibration & Telemetry](../docs/physics-calibration.md), and [Physics Measurements](../docs/physics-measurements.md).

- [net_render_test.gd](net_render_test.gd): Validates imported net geometry, deformation overrides, texture sampling, range bounds, and shader caching.
- [net_contact_test.gd](net_contact_test.gd): Covers solid net response, top-tape clearance, high-speed CCD, and silent edge-grazing.
- [collision_capture_test.gd](collision_capture_test.gd): Verifies close-range contact capture, pose timestamps, and contact state transitions.

## AI, Menu & Contact Suites

- [ai_test.gd](ai_test.gd): Validates all six difficulty tiers, feed/attack policies, reaction/prediction budgets, motion limits, full-paddle table clearance, spin shots, shuffled serve bags, spin fallback bias, out-of-bounds avoidance, low-height readiness, compound spin, historical net-cord fixtures, continuous rallies, and actual rubber/velocity outcomes. Also replays two high-spin PICO serves and verifies Pro uses fewer advanced shots than Master.
- [menu_flow_test.gd](menu_flow_test.gd): Validates flat VR menu navigation, six-tier cycling, match-start option application, silent live-ball net touches, post-settlement serve-net LET/fault rules, solid AI paddles across intermissions, scoring stroke separation (`new_stroke=false` vs genuine double hit), and **i18n parity/locale switching** (`en`, `zh`, and unsupported-locale fallback to `en`).
- [ai_motion_test.gd](ai_motion_test.gd): Checks first/second translational and angular differences, short-deadline non-teleportation, dual-sided forehand/backhand selection, handle orientation, late-ball face retention, reset continuity, and timed arrival. Export motion traces with `godot --headless --xr-mode off --path . --fixed-fps 90 --scene res://tests/ai_test.tscn -- --no-debug-log --motion-trace`.
- [native_performance_probe.gd](native_performance_probe.gd) and [ai_motion_probe.gd](ai_motion_probe.gd): CPU microbenchmarks for shot solving, streaming interception, per-step serve search, and motion hot paths.
- [pico_contacts.rs](../rust/physics_core/tests/pico_contacts.rs) & [pico_continuous_contacts.json](fixtures/pico_continuous_contacts.json): Replay captured PICO close-range paddle inputs while preserving contact-latch state. [pico_ai_short_and_own_half.json](fixtures/pico_ai_short_and_own_half.json) provides post-collision center-of-mass states for short-ball and high-tier AI regressions.

## Python Regressions

Standard-library Python test suites:

```sh
python3 tests/performance_summary_test.py
python3 tests/analyze_pico_collisions_test.py
python3 tests/analyze_pico_motion_test.py
python3 tests/apk_build_policy_test.py
```

`apk_build_policy_test.py` checks release vs. diagnostics package IDs, provider authorities, log policies, obfuscation preservation across nested `scripts/` directories, and ZIP compression. Obfuscated staging regression instructions are in [APK Build Guide](../docs/apk-build.md#52-release-obfuscation--compression).

Measured-physics calibration regressions (require local `reference_data/` datasets, `NumPy`, `h5py`, and a compiled `physics-calibrate` CLI):

```sh
CARGO_HOME="$PWD/.cargo-cache" cargo build --locked --manifest-path rust/Cargo.toml \
  -p pingpong-calibrate --release
PYTHONPATH=.tools/pylibs python3 tools/fit_flight_drag.py \
  --profile physics_profiles/measured-v1.json \
  --contact-profile physics_profiles/measured-v4.json \
  --output tests/results/measured-v5-fit.json \
  --apply-output-profile tests/results/measured-v5-candidate.json \
  --profile-id measured-v5
PYTHONPATH=.tools/pylibs python3 tools/validate_measured_physics.py \
  --profile physics_profiles/measured-v5.json \
  --output tests/results/measured-v5-validation.json \
  --native-cli rust/target/release/physics-calibrate --require-data
NATIVE_PHYSICS_CLI="$PWD/rust/target/release/physics-calibrate" \
  PYTHONPATH=.tools/pylibs python3 -m unittest discover -s tests -p measured_calibration_test.py
```

## Optional Development Probes

- [cpu_performance_probe.gd](cpu_performance_probe.gd), [net_convergence_probe.gd](net_convergence_probe.gd), and [net_sleep_probe.gd](net_sleep_probe.gd): Historical A/B probes requiring local `.tools/performance-backup/` scripts (absent from clean checkouts).
- [cycles_optimization_probe.gd](../tools/cycles_optimization_probe.gd): Desktop graphical comparison of static batching and backface culling (see [Performance & Maintenance](../docs/performance.md)).
- [run_pico_performance.ps1](../tools/run_pico_performance.ps1) / [run_pico_performance.py](../tools/run_pico_performance.py): On-device ADB telemetry collection scripts for prepared test headsets.
- Spatial audio mixing verification (requires graphical session + Dummy audio driver):
  ```powershell
  & $godot --xr-mode off --audio-driver Dummy --rendering-method mobile --rendering-driver d3d12 --resolution 320x240 --path . --scene res://tests/audio_test.tscn -- --no-debug-log
  ```

Headless regressions validate logic and physics behavior only; audio clarity, haptics, tracking feel, and sustained VR frame rate require testing on physical headset hardware.
