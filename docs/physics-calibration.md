# Physics calibration and device telemetry

The `physics-calibrate` binary (Rust package `pingpong-calibrate`) fits the same `pingpong_core` air, table and rubber contact functions used by native prediction. It runs offline without Godot, a headset, Python, network services or a stochastic optimizer. The runtime default is [default.json](../physics_profiles/default.json) (`profile_id: "measured-v5"`), built from the public measurements documented in [physics-measurements.md](physics-measurements.md). [sony-prior-v1.json](../physics_profiles/sony-prior-v1.json) retains the unscaled Sony AI aerodynamic prior used as the drag-fit input, and [baseline-v1.json](../physics_profiles/baseline-v1.json) retains the pre-measurement gameplay constants for synthetic recovery and comparison. The checked-in example is **SYNTHETIC** model output. Successful recovery from it checks the fitting implementation; it does not establish agreement with a real ball or rubber.

## Build and commands

From the repository root, with the Rust toolchain required by `rust/Cargo.toml`:

```sh
cargo build --manifest-path rust/Cargo.toml -p pingpong-calibrate --release
cargo test --manifest-path rust/Cargo.toml -p pingpong-calibrate
rust/target/release/physics-calibrate --help
rust/target/release/physics-calibrate validate --profile physics_profiles/baseline-v1.json

# Explicitly synthetic observations from a known baseline.
rust/target/release/physics-calibrate synthesize \
  --profile physics_profiles/baseline-v1.json --output /tmp/SYNTHETIC-measurements.json

# All groups are selected by default. Output includes the complete profile and diagnostics.
rust/target/release/physics-calibrate fit \
  --input physics_profiles/examples/synthetic-measurements-v1.json \
  --initial physics_profiles/baseline-v1.json \
  --output /tmp/synthetic-fit-v1.json --profile-id synthetic-fit-v1 \
  --diagnostics /tmp/synthetic-diagnostics.json

# A focused contact fit, leaving air coefficients at the initial profile values.
rust/target/release/physics-calibrate fit \
  --input /tmp/measured-contacts.json --initial physics_profiles/baseline-v1.json \
  --fit table,rubber --iterations 160 --huber 2 \
  --output /tmp/device-fit-v1.json --profile-id device-fit-v1

# Evaluate independent experiments without refitting the profile.
rust/target/release/physics-calibrate evaluate \
  --input /tmp/holdout-measurements.json --profile /tmp/device-fit-v1.json \
  --output /tmp/holdout-report.json
```

For an environment that restricts Cargo's home directory, prefix commands with `CARGO_HOME="$PWD/.cargo-cache"`. This is a build cache, not a runtime requirement. `fit`, `evaluate`, `validate`, and `synthesize` return exit code 2 on invalid options, schema/physics validation errors or I/O errors. A fit that reaches its iteration/stall limit still writes a validated candidate with `converged: false`, prints a warning and exits successfully; review diagnostics before adopting it. Existing output files are replaced. Use a new versioned destination for each calibration. Inputs, initial profile and diagnostics must use distinct paths from the output.

The checked-in measurement example is generated deterministically from `physics_profiles/examples/synthetic-truth-v1.json`, which intentionally differs from the baseline; it contains 48 varied flights and 36 contacts. Recreate it with `synthesize --profile physics_profiles/examples/synthetic-truth-v1.json --output /tmp/SYNTHETIC-measurements.json`. It includes extreme regimes to exercise coefficient recovery and is not a recipe for real-world acquisition.

## Rebuilding the public-data v5 profile

The measured flight pipeline is separate from the generic Rust parameter-recovery example above. It requires the local public datasets, NumPy and h5py. From the repository root:

```sh
CARGO_HOME="$PWD/.cargo-cache" cargo build --locked --manifest-path rust/Cargo.toml \
  -p pingpong-calibrate --release

# Fit only low-speed aerodynamic rows on AIMY training groups while preserving
# validated rubber and spin-decay parameters from the packaged profile.
PYTHONPATH=.tools/pylibs python3 tools/fit_flight_drag.py \
  --profile physics_profiles/sony-prior-v1.json \
  --contact-profile physics_profiles/default.json \
  --output tests/results/measured-v5-fit.json \
  --apply-output-profile tests/results/measured-v5-candidate.json \
  --profile-id measured-v5

# Evaluate the committed profile with the actual Rust flight kernel.
PYTHONPATH=.tools/pylibs python3 tools/validate_measured_physics.py \
  --profile physics_profiles/default.json \
  --output tests/results/measured-v5-validation.json \
  --native-cli rust/target/release/physics-calibrate --require-data

NATIVE_PHYSICS_CLI="$PWD/rust/target/release/physics-calibrate" \
  PYTHONPATH=.tools/pylibs python3 -m unittest discover -s tests -p measured_calibration_test.py
```

The candidate and reports are local ignored outputs, not source assets to commit. Use a distinct output path; the fitter refuses to overwrite its input profile or report with the candidate. The base must be the unscaled Sony aerodynamic prior, rather than repeatedly scaling an already fitted v5 profile. The explicit contact source preserves the measured rubber/spin work while replacing the invalid v4 table curve and high-speed drag scaling.

[measured_flight.py](../tools/measured_flight.py) fixes the cohort before fitting. AIMY groups use all five launch parameters, TT3D groups use whole recordings, and a versioned SHA-256 modulo-5 rule assigns test groups. Input hashes, accepted IDs and rejected quality counts are recorded in the fit manifest; validation checks its digest against the fitted profile and fails if preparation or inputs changed. Fifteen prefix samples fit the initial state; only later samples contribute to the 3D Euclidean position RMSE. No trajectory is removed because a candidate predicts it poorly. Low CD is selected using AIMY train only; high-speed CD remains at the Sony prior, and unknown-spin TT3D rollouts are diagnostic.

These public recordings were inspected in prior development: this is a reproducible internal holdout, not a new external experiment. The current test median improves while p90 worsens, so adoption requires reviewing both central and tail errors. The low-speed scaling and PMC unit correction are documented in [physics-measurements.md](physics-measurements.md).

## Exact runtime rollout interface

The `rollout --input REQUEST --profile PROFILE --output RESPONSE` CLI executes contact-free `integrate_flight` without parameter fitting. It uses the runtime semi-implicit integrator with steps no longer than 1 ms. The generic `evaluate` command retains the calibration library's RK4 integrator (steps no longer than 1/720 s); its trajectory residuals can therefore include integration-method differences. Use `rollout` for direct game-kernel comparisons.

A complete minimal request is shown below. This zero-time example echoes a known initial state without introducing rounded simulated values:

```json
{
  "schema_version": 1,
  "flights": [{
    "id": "example-001",
    "initial": {
      "position": [0.0, 1.0, 0.0],
      "velocity": [2.0, 1.0, 0.0],
      "spin": [0.0, 0.0, 0.0]
    },
    "times": [0.0]
  }]
}
```

With the v5 profile, the complete response is:

```json
{
  "schema_version": 1,
  "profile_id": "measured-v5",
  "flights": [{
    "id": "example-001",
    "states": [{
      "position": [0.0, 1.0, 0.0],
      "velocity": [2.0, 1.0, 0.0],
      "spin": [0.0, 0.0, 0.0]
    }]
  }]
}
```

Extend `times`, for example to `[0.0, 0.005, 0.010]`, to request future states; response states correspond to those times in order. Save the request as a local file and run:

```sh
rust/target/release/physics-calibrate rollout \
  --input tests/results/rollout-request.json \
  --profile physics_profiles/default.json \
  --output tests/results/rollout-response.json
```

Times must strictly increase within 0–5 s. IDs must be unique and nonempty; the limits are 10,000 flights, 2,000 times per flight and 1,000,000 total states. All vectors use SI units and Y up. The public-data adapter maps Z-up vectors to `[x,z,-y]` and reverses that mapping for scoring. This keeps preprocessing and scoring in Python while the reported trajectory comes from the game kernel.

The JSON parser uses `serde_json`'s `float_roundtrip` feature so serialized timestamps return to the same binary float values. A tiny parse drift around a nominal 1 ms interval can change `ceil(dt / 0.001)` and therefore the substep count. The optional native parity regression checks complete zero-spin trajectories at several speeds to an absolute tolerance of `1e-10`; set `NATIVE_PHYSICS_CLI` as above to execute it rather than skip it. This verifies software agreement, not physical accuracy.

Profile omissions are normalized by Rust for both runtime and offline loads; exported calibration metadata records the source of the effective configuration.

## Aerodynamic coefficient convention

The runtime drag law is `a_drag = -k(|v|) * |v| * v`; `drag_speed_values` therefore store the effective coefficient `k` in inverse metres, including density, ball area and mass. They are not dimensionless drag coefficients. With measured air density `rho`, dynamic viscosity `mu`, ball mass `m`, radius `r` and diameter `d = 2r`, convert the fitted curve to the conventional aerodynamic form using `Cd = 2*m*k/(rho*pi*r*r)` and `Re = rho*d*|v|/mu`. Fixed ball size and fixed ambient conditions make the speed knots equivalent to Reynolds-number knots. Record ambient conditions with physical measurements before comparing a fitted curve with published `Cd(Re)` data; the tool does not infer air density or viscosity from a flight alone. Magnus parameters retain the existing runtime spin-ratio law and are fitted with the same core acceleration function.

## Profile schema, versioning and runtime use

`schema_version` is the integer `1`. `profile_id` is a nonempty versioned identifier. Required numeric fields are `drag_speed_points`, `drag_speed_values`, `magnus_speed_points`, `magnus_speed_values`, `magnus_coeff`, `magnus_spin_ratio_knee`, `magnus_saturation_floor`, `spin_decay`, `table_restitution`, `table_friction`, and `rubber_speed_decay`. All values must be finite; curve speeds must be nonnegative and strictly increasing, with equally sized nonempty value arrays. Values are linearly interpolated and held at the endpoints outside the curve range.

Optional table impact-speed curves use `table_speed_points`, `table_restitution_values`, and `table_friction_values`. They must all be empty (the baseline) or nonempty with equal lengths, finite nonnegative values, strictly increasing normal-speed knots, and restitution values within 0–1.

Optional `aero_tables` contains Sony AI measured `drag_rows` and `magnus_rows`. The CLI accepts this field for validation and contact fitting, but `--fit drag,magnus` is rejected when the initial profile already carries `aero_tables`: those rows are evaluated directly, so fitting the legacy one-dimensional ordinates would be inert. Use `--fit table,rubber` with a measured profile, or fit the legacy air curves on a profile without `aero_tables`. Rubber presets may also carry optional `restitution_slope_per_m_s` and `spin_damping`; the former enables the linear `e0 + slope*|vn|` law and is fitted in place of `restitution_at_speed`. The independent variable is `abs(incoming_velocity.y)`, not total speed. With empty curves, the scalar `table_restitution` and `table_friction` apply. With supplied knots, `--fit table` fits every restitution/friction ordinate while keeping knots and scalar fallbacks fixed. Use enough normal-speed coverage to identify each segment; endpoints outside measured speeds remain extrapolation. For example, initialize knots `[0,1,4,10]`, restitution ordinates `[0.915,0.915,0.915,0.915]` and friction ordinates `[0.25,0.25,0.25,0.25]` in a copy of the baseline before fitting a varied drop/bounce dataset.

`rubber_presets` is an optional object keyed by preset identifier (`soft`, `balanced`, `hard` in the baseline). When absent, core defaults apply. When supplied, every preset must explicitly contain `name` (uppercase), `restitution_at_rest`, `restitution_at_speed`, `friction`, `lateral_restitution`, and `throw_coefficient`. The CLI rejects unknown top-level fields except `calibration`, and rejects unknown/missing fields inside supplied presets. The runtime core supports partial profiles for compatibility; the CLI deliberately requires the full air/table profile to prevent accidental defaulting of a misspelled or omitted fitted coefficient.

Fitted output always expands every field, includes all rubber presets and embeds a `calibration` object with tool name/version, method, measurement provenance, optimizer options and diagnostics. The JSON Schema in `physics_profiles/profile-schema-v1.json` describes structural constraints; `validate` additionally checks coupled constraints, equal curve lengths and ascending knots. The physics core does not use `calibration` metadata in calculations; `NativePhysics` preserves it when exporting the effective profile for telemetry. Do not change schema version for new parameter estimates; change `profile_id` and keep the original capture plus report. A field-layout change requires a new schema and migration.

The integration owner loads the chosen JSON through `NativePhysics` and ensures native prediction and the live ball use the same profile. `PhysicsTelemetry` only records observations and does not load or activate profiles. Copy a fitted profile to a new project resource or a user profile location supported by the runtime, select it explicitly, then check that runtime diagnostics identify that profile. Fitting a file does not automatically activate it.

## Measurement schema

Input is either one strict JSON object or the telemetry JSONL envelope described below. Units are metres, seconds, metres per second and radians per second, in world coordinates with **Y up**. Never supply revolutions per minute as radians per second (`rad/s = rpm * 2π / 60`). Position is the ball centre. Velocity and spin are instantaneous world vectors, not paddle-local vectors. Contact normals point from the surface toward the ball.

```json
{
  "schema_version": 1,
  "provenance": "SYNTHETIC schema illustration only; rounded values, not physical measurements",
  "trajectories": [{
    "id": "flight-001",
    "samples": [
      {"t": 0.0, "position": [0, 1, 0], "velocity": [2, 1, 0], "spin": [0, 0, 0]},
      {"t": 0.1, "position": [0.197, 1.050, 0], "velocity": [1.947, 0.005, 0], "spin": [0, 0, 0]}
    ]
  }],
  "contacts": [{
    "kind": "rubber",
    "rubber": "balanced",
    "normal": [0, 1, 0],
    "paddle_velocity": [0, 0, 0],
    "velocity_in": [0, -1, 0], "spin_in": [0, 0, 0],
    "velocity_out": [0, 0.81, 0], "spin_out": [0, 0, 0]
  }]
}
```

`provenance` is required and must describe the source. `trajectories` and `contacts` default to empty arrays, but at least one observation is required. Every trajectory needs at least two samples with strictly increasing `t`. Gaps greater than one second and flight segments longer than 30 seconds are rejected. Start a new trajectory at each launch, discontinuity, table/paddle/net/floor contact, reset or grab. No contact may occur between samples of a fitted trajectory. The initial position, velocity and spin of each segment are treated as known, not optimized. All three observation vectors are required; position-only reconstruction and hidden-spin estimation are outside this CLI.

A table contact uses `kind: "table"`; a paddle contact uses `kind: "rubber"` and requires a matching `rubber` preset key. Both require incoming/outgoing linear and angular velocity. `normal` defaults to `[0,1,0]` and `paddle_velocity` defaults to zero. Table fitting assumes a horizontal stationary table and ignores those two fields. Rubber normals must be unit vectors. Capture immediately before and after the contact response; do not mix velocities from later physics frames or use the paddle's already recoiled velocity. Extra measurement keys are rejected, so put source notes in `provenance` or a separate acquisition record.

## Capturing telemetry on desktop or a device

Telemetry is off by default. `scripts/physics_telemetry.gd` defines `class_name PhysicsTelemetry` with static `enabled()`, `output_path()`, `record(event: String, data: Dictionary)` and `flush()`. It needs no autoload. Enable it with either `physics/telemetry/enabled=true` in project settings or a user argument:

```sh
godot --path . -- --physics-telemetry
# Headless desktop capture (use your normal benchmark scene/session):
godot --headless --xr-mode off --path . -- --physics-telemetry
```

On an Android/headset build, include `--physics-telemetry` in the Godot remote-debug/export command line, or enable the project setting in a dedicated capture build. Perform the same repeatable tosses/hits on the target device at the production physics tick rate and renderer settings. Verify the recorder's `output_path()`, capture enough segments, then call `flush()` on normal quit. Files are under `user://physics_telemetry/<unix-seconds>-<monotonic-us>.jsonl`; `OS.get_user_data_dir()` gives the platform's absolute base directory. Retrieve the directory through your device development file transfer tool. For a **debuggable** Android package, one possible workflow is:

```sh
# Replace PACKAGE with this build's application ID. Inspect first; storage paths vary by export.
adb shell run-as PACKAGE ls files
adb shell run-as PACKAGE ls files/physics_telemetry
adb exec-out run-as PACKAGE cat files/physics_telemetry/SESSION.jsonl > device-session.jsonl
```

`run-as` is unavailable for non-debuggable packages. Use a debug capture build or the application's explicit export/file transfer workflow; do not assume a desktop `user://` path matches Android scoped storage. The recorder makes no network requests and never uploads a capture. Long sessions grow the file; plan short acquisition runs and archive/delete completed sessions through your usual device tools.

Each line is a standalone JSON object:

```json
{"schema_version":1,"event":"trajectory_sample","monotonic_us":123456,"data":{"trajectory_id":"flight-001","t":0.0,"position":[0,1,0],"velocity":[2,1,0],"spin":[0,0,0]}}
```

The helper recursively converts `Vector3` to arrays, rejects nonfinite/unsupported values, buffers at most 128 event records, writes/flushes at least once per second while recording, and disables itself with a warning on I/O failure. A forced crash can lose the current buffer. Explicit `flush()` also emits the partial timing window. Disk serialization and flushing have capture overhead; compare enabled/disabled timing runs when measuring performance.

The integration contract is:

| Event | Required data for fitting or interpretation |
| --- | --- |
| `session` | Emitted automatically: provenance explicitly says simulated device observations, units, engine version and tick rate |
| `trajectory_sample` | Exactly `trajectory_id`, `t`, `position`, `velocity`, `spin`; use a unique ID per free-flight segment |
| `paddle_hit` | `velocity_in`, `spin_in`, `velocity_out`, `spin_out`, `rubber`, `normal`, `paddle_velocity`; extra runtime diagnostics are permitted |
| `table_bounced` | `velocity_in`, `spin_in`, `velocity_out`, `spin_out`; extra diagnostics are permitted |
| `physics_timing` | `duration_us`: elapsed time around the physics work being profiled; passed to the helper, aggregated instead of written per step |
| `physics_timing_distribution` | Emitted approximately once per second: count, window, min/max/mean and nearest-rank p50/p95/p99 in microseconds; `context` preserves timing labels such as backend, and label changes close the current window |
| `prediction_actual` | Integration records predicted and actual position/velocity, target/event ID, horizon and error; retained for validation, not used as fitting ground truth |

Do not label a whole physics delta as execution duration: use `Time.get_ticks_usec()` around the measured work. A monitor-derived whole-engine timing should have its own event/field so its scope remains clear. Compare predictions to observations from the same launch/contact sequence and time horizon. Telemetry from this simulator can reveal integration mismatches and device scheduling costs; it cannot measure the aerodynamics of a physical ball.

The CLI reads these envelopes directly:

```sh
rust/target/release/physics-calibrate fit \
  --input device-session.jsonl --initial physics_profiles/baseline-v1.json \
  --output /tmp/device-consistency-v1.json --profile-id device-consistency-v1
```

The importer groups samples by trajectory ID, ignores singleton segments and non-fitting event types, and maps paddle/table envelopes to contacts. Timestamps inside `data.t` are required; envelope wall/monotonic timestamps are not substituted for simulation time. Contact diagnostic extras are discarded; incomplete contact records fail with a line-numbered error. Do not concatenate sessions with colliding trajectory IDs without assigning unique prefixes.

## Acquiring physical measurements

For actual calibration, use an independent high-frame-rate/stereo tracking system with a calibrated world scale and clock. Use a visibly marked ball or a validated spin sensor to estimate angular velocity; fit position/velocity with a smoothing procedure that reports uncertainty instead of finite-differencing raw noisy video. Record the acquisition method, frame rate, timestamp alignment, camera calibration, ball diameter/mass, air conditions, table surface and rubber identity/condition. Preserve raw footage and tracking estimates. Export independent observations in the strict measurement schema and make the provenance explicit.

Collect nonspinning flights across the intended speed range to constrain drag. Add flights with different spin axes and spin-to-speed ratios below, through and above the Magnus transition. Collect long enough clean flight intervals to observe spin decay. Table drops at varied normal speed plus oblique/high-slip bounces identify restitution and Coulomb friction; near-zero slip alone does not identify the friction cap. Rubber tests need several normal speeds from near rest through and beyond the restitution decay scale, moving-paddle velocity, varied spin, and both sticking and sliding contacts. Each rubber preset must be measured separately. High-speed clips are especially useful, but saturation at the runtime's ball speed/spin caps destroys information; collect unsaturated contacts too.

Set `--position-sigma`, `--velocity-sigma` and `--spin-sigma` to realistic measurement standard deviations. Defaults are `0.002 m`, `0.03 m/s` and `2 rad/s`; they are convenient weights, not claims about sensor precision. Hold out complete flights and contact experiments before fitting, then compare predicted trajectories/contact outputs against those independent records. Never split adjacent frames of the same flight across training and holdout sets. Inspect residuals across speed, spin ratio and contact regime; a low aggregate training loss alone is insufficient.

## Objective, constraints and diagnostics

The objective uses full free-flight rollouts initialized at each segment's first observation, with normalized position, velocity and spin errors at every later sample. RK4 steps are at most 1/720 s and exponential spin decay is applied within stages; `air_acceleration` already includes gravity. Contacts call the exact core table/rubber functions, including Coulomb limits, passive-energy correction and runtime speed/spin caps. The runtime uses its own finite-step integrator, so small discretization differences can remain when fitting simulator telemetry; inspect prediction-vs-actual telemetry and compare step sizes before attributing those errors to materials.

A custom bounded Levenberg–Marquardt implementation uses finite-difference Jacobians, Huber iteratively reweighted least squares, normalized parameter ranges, damping and projected trial steps. It was chosen to keep the independent CLI small, deterministic and auditable without bringing in a general optimizer dependency. `--huber` is the transition in normalized residual units (default 2). No randomness is involved; identical input/profile/options produce identical output, without timestamps or local paths inserted into fitted metadata. This is a local optimizer; difficult datasets should be tried from multiple physically plausible initial profiles and checked on held-out experiments.

Curve speed knots are fixed. All drag ordinates are fitted; the **first Magnus ordinate is fixed** because a free global Magnus coefficient and every free curve ordinate have an exact multiplicative scale ambiguity. The remaining Magnus curve values, coefficient, spin-ratio knee/floor, spin decay, table restitution/friction (scalars or all supplied speed-curve ordinates), shared rubber speed-decay scale, and all five coefficients for every observed rubber preset can be fitted. Groups without applicable measurements are left at initial values. Unobserved rubber presets are never optimized.

| Fitted parameter | Bounds |
| --- | --- |
| Drag ordinates | 0.001–0.5 |
| Free Magnus speed ordinates | 0.05–3.0 |
| Magnus coefficient | 0.00001–0.02 |
| Magnus knee / saturation floor | 0.01–2.0 / 0.05–1.0 |
| Spin decay | 0–5 s⁻¹ |
| Table restitution / friction (scalar or ordinate) | 0.1–1.0 / 0–2.0 |
| Rubber speed-decay scale | 0.1–80 m/s |
| Rubber rest / fast restitution | 0.55–0.95 / 0.50–0.92, with fast ≤ rest |
| Rubber linear restitution slope | -0.05–0 m⁻¹ |
| Rubber spin damping | 0.50–1.0 |
| Rubber friction / lateral restitution / throw | 0.40–1.20 / 0.30–0.90 / 1.0–1.35 |

Rubber restitution's coupled inequality is projected along with scalar bounds. Diagnostics give initial/final robust objective, convergence status, iteration count, residual/parameter counts, normalized RMS, outlier-component count, fitted parameter bounds, per-parameter Jacobian sensitivity and near-collinear-pair warnings. Sensitivities refer to normalized parameter ranges. A zero sensitivity means that this experiment cannot identify the parameter, not that its physical value is zero. At-bound results and highly correlated parameters need additional experimental regimes. Diagnostics are local and do not provide calibrated confidence intervals or prove global identifiability. Keep the reports, compare independent captures, and do not promote a synthetic or purely simulated fit as a measured physical profile.

Diagnostics also include per-flight and per-contact velocity/spin component RMS in physical units, plus per-flight position component RMS. `evaluate --input HOLDOUT --profile PROFILE` returns those same errors without modifying or refitting the profile; omit `--output` to print JSON to stdout. The robust objective and normalized RMS depend on the configured sigmas, so compare reports using identical weights. The outlier count counts scalar residual components, not entire experiments.

## Validation coverage

`rust/calibrate/tests/cli.rs` launches the actual binary to check help/error codes, strict malformed-input rejection, synthetic provenance, fitting, profile validation and byte-for-byte reproducibility. `rust/calibrate/tests/recovery.rs` recovers all fitted air/table/rubber parameters from deliberately varied synthetic trajectories and contacts, checks a gross tracking outlier with robust loss, verifies telemetry import and reports missing sensitivity when spin is absent. These checks establish implementation behavior for known model-generated observations; real measurement validation is a separate acquisition task.
