# Empirical Table Tennis Physics Data & Parameter Reference

This document specifies the data sources, unit conversions, and validation boundaries behind the default [default.json](../physics_profiles/default.json) (`profile_id: "measured-v5"`) physics profile. Calibration CLI usage and holdout tooling are documented in [Physics Calibration & Telemetry](physics-calibration.md). Raw external datasets are stored locally under `reference_data/table_tennis/` (gitignored; cataloged in `sources.csv`).

## 1. Profile Summary & Evidence Boundaries

| Component | Active Implementation | Evidence Boundary |
| --- | --- | --- |
| Default Profile | `res://physics_profiles/default.json` | Rust is the sole physics backend |
| Aerodynamics | Sony AI 2D `CD(Re, Sp)` and `CM(v, \|ω\|)` tables | Low-speed `CD` calibrated on AIMY training groups; high-speed `CD` and `CM` retain literature priors |
| Table Restitution | Piecewise curve vs. normal impact speed | Low-speed TT3D anchors; 5–10 m/s from PMC Fig. 1 plastic-ball regression; >10 m/s unvalidated |
| Rubber Restitution | `e = e0 + slope * \|vn\|` | Inverted-rubber regression presets verified on official test splits |
| Spin Decay | `0.30 s^-1` | Estimated from literature 1.8 m flight decay summary; no independent spin ground-truth fit |

[baseline-v1.json](../physics_profiles/baseline-v1.json) retains pre-measurement gameplay defaults for comparison, and [sony-prior-v1.json](../physics_profiles/sony-prior-v1.json) provides the unscaled Sony aerodynamic prior used when rebuilding the calibrated profile. Superseded intermediate drafts (`measured-v2` through `measured-v4`) were removed after consolidating into `default.json`.

## 2. Aerodynamics & Low-Speed Training Fit

Sony AI's [Sim-to-Real Table Tennis Physics](https://arxiv.org/abs/2606.28805) provides `CD(Re, Sp)` and `CM(v, |ω|)`. Conversions assume air density `1.225 kg/m³`, ball radius `0.02 m`, and mass `0.0027 kg`:

```text
k = 0.5 * rho * CD * pi * r^2 / m = 0.28507044 * CD   [1/m]
Magnus acceleration factor = rho * (4 * pi * r^3 / 3) / m * CM = 0.01520376 * CM
```

In `v5`, the `2.5` and `7.5 m/s` drag rows are scaled by **0.80** (selected via Huber grid search `0.50–1.50` in `0.05` steps on AIMY training groups only), while `12.5` and `17.5 m/s` retain the unscaled Sony prior (**1.00**). Because AIMY equal-wheel-speed launches act as a zero-spin proxy, non-zero spin-ratio columns remain uncalibrated independently.

`CD` interpolates linearly across speed and spin-ratio nodes. When the final row is below `30 m/s`, the last two rows extrapolate to `30 m/s` (clamped at `CD >= 0`) and hold that endpoint; `CM` holds its `2.0–17.0 m/s` endpoints outside the table. When `aero_tables` is present, the native solver uses the 2D tables directly while `drag_speed_values` mirrors zero-spin equivalent `k` for legacy tools.

## 3. Deterministic Cohort Splits & Trajectory Scoring

[tools/measured_flight.py](../tools/measured_flight.py) enforces identical cohort preparation across fitting and validation:

- **Group Keys & Split (`flight-groups-v1`)**: AIMY groups by all five `launch_param` values; TT3D groups by whole recording. Groups where `SHA-256(version:group)[:64 bits] % 5 == 0` go to `test`, yielding **281 train / 75 test** (AIMY) and **123 train / 33 test** (TT3D).
- **Quality Filtering**: Filters strictly on finite values, duration, timing gaps, prefix residuals, and velocity spikes—never on candidate model residuals. AIMY trajectories truncate at `Z = 0.82 m` pre-contact buffer to prevent missed low bounces.
- **Scoring**: The first 15 samples fit initial position and velocity quadratically; simulation evaluates 3D Euclidean position RMSE (`sqrt(mean(||p_sim - p_obs||^2))`) on subsequent future samples, reporting median, p90, and max.

Because these public datasets were inspected during earlier development, evaluations represent **reproducible internal holdouts** rather than fresh external benchmarks. Comparing `v5` against the unscaled Sony baseline via the actual Rust `integrate_flight` kernel on the fixed AIMY cohort:

| Split | Count | Sony Baseline RMSE (Med / p90) | Default Profile `v5` (Med / p90) |
| --- | ---: | ---: | ---: |
| `train` | 281 | 24.03 / 132.91 mm | 19.64 / 139.91 mm |
| `test` | 75 | 26.02 / 163.69 mm | 20.43 / 172.01 mm |

Relative to the Sony baseline, `v5` improves test median RMSE by ~21%, though test p90 increases to `172.01 mm` (max ~`360 mm`).

## 4. Table Restitution & PMC Unit Correction

[PMC 2017 Figure 1](https://pmc.ncbi.nlm.nih.gov/articles/PMC5304273/#j_hukin-2017-0004_fig_001) plots normal impact speed in **km/h**; the plastic-ball red regression is:

```text
e = 1.0002 - 0.0058 * abs(vn_kmh)
  = 1.0002 - 0.02088 * abs(vn_mps)
```

| Normal Impact Speed | v5 Restitution (`e`) | Source / Policy |
| --- | ---: | --- |
| 0 m/s | 0.9000 | Low-speed anchor |
| 2 m/s | 0.9200 | TT3D low-speed anchor |
| 5 m/s | 0.8958 | PMC plastic-ball regression |
| 7.5 m/s | 0.8436 | PMC plastic-ball regression |
| 10 m/s | 0.7914 | PMC plastic-ball regression |
| >10 m/s | 0.7914 | Held endpoint (unvalidated runtime policy) |

Table friction stays `μ = 0.25`. On TT3D bounce subsets (200 Hz tracking), `raw` (839 events) yields COR RMSE `0.0633` and `eval` (137 events) yields `0.0544`, confirming low-speed order of magnitude.

## 5. Rubber Presets & Spin Decay

`tt_rackets_bounce` official splits validate normal/tangential rubber response ([default.json](../physics_profiles/default.json)):

| Preset | `e0` | `slope` (`/ (m/s)`) | `μ` | `lateral` |
| --- | ---: | ---: | ---: | ---: |
| `SOFT` | 0.813 | −0.0179 | 0.60 | 0.65 |
| `BALANCED` | 0.870 | −0.0185 | 0.60 | 0.65 |
| `HARD` | 0.917 | −0.0217 | 0.60 | 0.65 |

`spin_damping = 0.805` follows the Sony prior. Official test COR RMSE across `R01`/`R02`/`R03`/`R04`/`R09` is `0.0242 / 0.0243 / 0.0354 / 0.0312 / 0.0257` (aggregate normalized contact score `0.1896`). Air spin decay (`0.30 s^-1`) produces ~19.70% speed loss and ~2.98% spin loss over a 1.8 m, 20 m/s, 100 rps flight.

## 6. Rebuilding & Verification

Requires local `reference_data/`, `NumPy`, `h5py`, and `physics-calibrate`:

```sh
CARGO_HOME="$PWD/.cargo-cache" cargo build --locked --manifest-path rust/Cargo.toml \
  -p pingpong-calibrate --release

PYTHONPATH=.tools/pylibs python3 tools/fit_flight_drag.py \
  --profile physics_profiles/sony-prior-v1.json \
  --contact-profile physics_profiles/default.json \
  --output tests/results/measured-v5-fit.json \
  --apply-output-profile tests/results/measured-v5-candidate.json \
  --profile-id measured-v5

PYTHONPATH=.tools/pylibs python3 tools/validate_measured_physics.py \
  --profile physics_profiles/default.json \
  --output tests/results/measured-v5-validation.json \
  --native-cli rust/target/release/physics-calibrate --require-data

NATIVE_PHYSICS_CLI="$PWD/rust/target/release/physics-calibrate" \
  PYTHONPATH=.tools/pylibs python3 -m unittest discover -s tests -p measured_calibration_test.py

CARGO_HOME="$PWD/.cargo-cache" cargo run --locked --manifest-path rust/Cargo.toml \
  -p pingpong-calibrate -- validate --profile physics_profiles/default.json
```

See [Physics Calibration & Telemetry](physics-calibration.md) and [Native Physics Builds](native-physics.md) for full calibration and regression procedures.
