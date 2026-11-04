#!/usr/bin/env python3
"""Validate measured profiles on fixed cohorts without refitting.

Table: TT3D raw/eval COR plus the unit-correct plastic-ball Figure 1 prior.
Rubber: official tt_rackets test split. Flights: deterministic whole-recording
splits shared with fit_flight_drag, with no residual-based sample exclusions.
The existing public recordings have been inspected during development; these
splits are reproducible internal holdouts, not fresh external acquisitions.
Run: PYTHONPATH=.tools/pylibs python3 tools/validate_measured_physics.py
"""
from __future__ import annotations

import argparse
import csv
import hashlib
import json
import math
import statistics
from pathlib import Path

try:
    from .measured_flight import drag_cd, evaluate, load_aimy, load_tt3d, projected_drag, sample_curve
    from .fit_flight_drag import PMC_URL, pmc_plastic_restitution
except ImportError:
    from measured_flight import drag_cd, evaluate, load_aimy, load_tt3d, projected_drag, sample_curve
    from fit_flight_drag import PMC_URL, pmc_plastic_restitution

ROOT = Path(__file__).resolve().parents[1]
MEASUREMENTS = ROOT / "reference_data" / "table_tennis" / "measurements"
DATASETS = ROOT / "reference_data" / "table_tennis" / "datasets"
RUBBER_ROOT = DATASETS / "tt_rackets_bounce" / "data"
AIMY_H5 = DATASETS / "AIMY_trajectories" / "MN5008_grid_data_all.hdf5"

BALL_RADIUS = 0.02
BALL_INERTIA = (2.0 / 3.0) * 0.0027 * BALL_RADIUS * BALL_RADIUS
PRESET_FOR_RACKET = {
    1: "hard",
    2: "balanced",
    3: "balanced",
    4: "soft",
    9: "balanced",
}


def table_report(profile):
    rows = list(csv.DictReader((MEASUREMENTS / "15_TT3D_table_bounce_events.csv").open()))
    result = {}
    for part in ("raw", "eval", "ALL"):
        selected = [r for r in rows if part == "ALL" or r["dataset_part"] == part]
        errors = []
        for row in selected:
            speed = abs(float(row["vz_in_m_s"]))
            actual = float(row["restitution_e"])
            predicted = sample_curve(profile["table_speed_points"], profile["table_restitution_values"], speed)
            errors.append(predicted - actual)
        result[part] = {
            "n": len(errors),
            "rmse": math.sqrt(sum(e * e for e in errors) / len(errors)),
            "mae": sum(abs(e) for e in errors) / len(errors),
            "bias": sum(errors) / len(errors),
        }
    # Published regression, not a raw independent validation set. Figure 1
    # labels and km/h axis take precedence over the swapped labels in the prose.
    result["pmc_plastic_prior"] = {
        "source": PMC_URL, "input_unit": "km/h", "slope_per_m_s": -0.02088,
        "points": {
            str(speed): {"reference_e": pmc_plastic_restitution(speed),
                         "profile_e": sample_curve(profile["table_speed_points"], profile["table_restitution_values"], speed)}
            for speed in (5.0, 7.5, 10.0)
        },
        "above_10_m_s": "No independently validated normal-impact data; endpoint policy only",
    }
    return result


def rubber_contact(velocity_in, spin_in, restitution, friction, lateral, damping):
    n = (0.0, 0.0, 1.0)
    vx, vy, vz = velocity_in
    wx, wy, wz = spin_in
    # rel = v + omega x (-r*n)
    rx, ry, rz = 0.0, 0.0, -BALL_RADIUS
    rel = (vx + wy * rz - wz * ry,
           vy + wz * rx - wx * rz,
           vz + wx * ry - wy * rx)
    signed = rel[2]
    if signed >= -0.02:
        return list(velocity_in), list(spin_in), 0.0
    normal_speed = -signed
    tangent = (rel[0], rel[1], 0.0)
    delta = (-tangent[0] * (1.0 + lateral), -tangent[1] * (1.0 + lateral), 0.0)
    length = math.sqrt(delta[0] ** 2 + delta[1] ** 2 + delta[2] ** 2)
    max_delta = 2.5 * friction * (1.0 + restitution) * normal_speed
    if length > max_delta and length > 1e-12:
        scale = max_delta / length
        delta = (delta[0] * scale, delta[1] * scale, delta[2] * scale)
    out = (vx + delta[0] / 2.5,
           vy + delta[1] / 2.5,
           vz + (1.0 + restitution) * normal_speed)
    # omega' = omega - n x delta * (0.6/r)
    out_spin = (wx - (0.0 * delta[2] - 1.0 * delta[1]) * (0.6 / BALL_RADIUS),
                wy - (1.0 * delta[0] - 0.0 * delta[2]) * (0.6 / BALL_RADIUS),
                wz - (0.0 * delta[1] - 0.0 * delta[0]) * (0.6 / BALL_RADIUS))
    # Normal-axis spin damping.
    out_spin = (out_spin[0], out_spin[1], out_spin[2] * damping)
    before = 0.5 * 0.0027 * sum(x * x for x in velocity_in) + 0.5 * BALL_INERTIA * sum(x * x for x in spin_in)
    after = 0.5 * 0.0027 * sum(x * x for x in out) + 0.5 * BALL_INERTIA * sum(x * x for x in out_spin)
    if after > before and after > 1e-7:
        scale = math.sqrt(before / after)
        out = tuple(velocity_in[i] + (out[i] - velocity_in[i]) * scale for i in range(3))
        out_spin = tuple(spin_in[i] + (out_spin[i] - spin_in[i]) * scale for i in range(3))
    return list(out), list(out_spin), normal_speed


def rubber_report(profile):
    paths = {racket_id: RUBBER_ROOT / "test" / f"racket_{racket_id:02d}.csv"
             for racket_id in PRESET_FOR_RACKET}
    missing = [str(path) for path in paths.values() if not path.is_file()]
    if missing:
        raise FileNotFoundError("Official rubber test data missing: " + ", ".join(missing))
    result = {}
    all_scores = []
    for racket_id, preset_name in PRESET_FOR_RACKET.items():
        path = paths[racket_id]
        preset = profile["rubber_presets"][preset_name]
        errors = []
        cor_errors = []
        for row in csv.DictReader(path.open()):
            velocity_in = [float(row[f"v_in_{axis}"]) for axis in "xyz"]
            spin_in = [float(row[f"spin_before_{axis}"]) for axis in "xyz"]
            velocity_out = [float(row[f"v_out_{axis}"]) for axis in "xyz"]
            spin_out = [float(row[f"spin_after_{axis}"]) for axis in "xyz"]
            normal_speed = -velocity_in[2]
            restitution = preset["restitution_at_rest"] + preset["restitution_slope_per_m_s"] * normal_speed
            restitution = max(0.40, min(0.95, restitution))
            cor_errors.append(restitution - velocity_out[2] / normal_speed)
            predicted_v, predicted_spin, _ = rubber_contact(
                velocity_in, spin_in, restitution, preset["friction"],
                preset["lateral_restitution"], preset["spin_damping"])
            errors.extend((predicted_v[i] - velocity_out[i]) / 2.0 for i in range(3))
            errors.extend((predicted_spin[i] - spin_out[i]) / 80.0 for i in range(3))
        score = math.sqrt(sum(e * e for e in errors) / len(errors))
        cor_rmse = math.sqrt(sum(e * e for e in cor_errors) / len(cor_errors))
        all_scores.append(score)
        result[f"racket_{racket_id:02d}"] = {
            "preset": preset_name, "n": len(cor_errors), "cor_rmse": cor_rmse,
            "contact_score": score,
        }
    result["overall_contact_score"] = statistics.mean(all_scores)
    return result


def magnus_cm(profile, speed, omega):
    rows = profile["aero_tables"]["magnus_rows"]
    values = []
    for row in rows:
        value = row["m1"] * omega + row["s"] if omega <= row["omega_b"] else row["a"] * omega * omega + row["b"] * omega + row["c"]
        values.append(max(value, 0.0))
    clamped = max(rows[0]["speed"], min(speed, rows[-1]["speed"]))
    for index in range(1, len(rows)):
        if clamped <= rows[index]["speed"]:
            t = (clamped - rows[index - 1]["speed"]) / (rows[index]["speed"] - rows[index - 1]["speed"])
            return values[index - 1] + (values[index] - values[index - 1]) * t
    return values[-1]


def flight_decay_report(profile):
    rho = 1.225
    drag_per_cd = 0.5 * rho * math.pi * BALL_RADIUS * BALL_RADIUS / 0.0027
    magnus_per_cm = rho * (4.0 / 3.0 * math.pi * BALL_RADIUS ** 3) / 0.0027
    result = {}
    for initial_speed in (10.0, 15.0, 20.0, 25.0):
        initial_spin = 100.0 * 2.0 * math.pi
        position = [0.0, 1.0, 0.0]
        velocity = [initial_speed, 0.0, 0.0]
        spin = [0.0, 0.0, initial_spin]
        elapsed = 0.0
        dt = 0.0002
        while position[0] < 1.8:
            speed = math.sqrt(sum(x * x for x in velocity))
            omega = math.sqrt(sum(x * x for x in spin))
            spin_ratio = omega * BALL_RADIUS / max(speed, 1.0e-6)
            cross = [
                spin[1] * velocity[2] - spin[2] * velocity[1],
                spin[2] * velocity[0] - spin[0] * velocity[2],
                spin[0] * velocity[1] - spin[1] * velocity[0],
            ]
            k = drag_per_cd * drag_cd(profile, speed, spin_ratio)
            a = [
                -velocity[i] * k * speed + magnus_per_cm * magnus_cm(profile, speed, omega) * cross[i]
                for i in range(3)
            ]
            a[1] -= 9.80665
            for i in range(3):
                velocity[i] += a[i] * dt
                spin[i] *= math.exp(-profile["spin_decay"] * dt)
                position[i] += velocity[i] * dt
            elapsed += dt
        final_speed = math.sqrt(sum(x * x for x in velocity))
        final_spin = math.sqrt(sum(x * x for x in spin))
        result[str(initial_speed)] = {
            "speed_loss_percent": (1.0 - final_speed / initial_speed) * 100.0,
            "spin_loss_percent": (1.0 - final_spin / initial_spin) * 100.0,
            "time_s": elapsed,
        }
    return result


def aimy_report(profile, native_cli=None, profile_path=None):
    try:
        flights, manifest = load_aimy()
    except (ImportError, FileNotFoundError) as error:
        return {"available": False, "reason": str(error)}
    return {"available": True, "manifest": manifest,
            "metric": "3D Euclidean position RMSE after the initial-state prefix; no error-based exclusions",
            "evaluation": evaluate(profile, flights, native_cli, profile_path)}


def tt3d_report(profile, native_cli=None, profile_path=None):
    try:
        flights, manifest = load_tt3d()
    except (ImportError, FileNotFoundError) as error:
        return {"available": False, "reason": str(error)}
    return {"available": True, "manifest": manifest,
            "limitations": "Unknown spin: zero-spin trajectory errors and projected CD are diagnostics, not a calibrated spin model",
            "zero_spin_hypothesis": evaluate(profile, flights, native_cli, profile_path),
            "projected_drag_diagnostic": projected_drag(flights)}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--profile", default=str(ROOT / "physics_profiles" / "measured-v5.json"))
    parser.add_argument("--output", default=str(ROOT / "tests" / "results" / "measured-physics-validation.json"))
    parser.add_argument("--require-data", action="store_true", help="Fail if flight datasets/dependencies are missing")
    parser.add_argument("--native-cli", help="physics-calibrate binary with rollout support; uses the exact runtime integrator")
    args = parser.parse_args()
    if Path(args.profile).resolve() == Path(args.output).resolve():
        parser.error("Profile and report must use distinct paths")
    profile = json.loads(Path(args.profile).read_text())
    report = {
        "schema_version": 2,
        "profile_id": profile["profile_id"],
        "limitations": "Public datasets were inspected during development; deterministic internal splits do not replace a fresh external validation. Flight decay is a scenario comparison, not a fitted target.",
        "table": table_report(profile),
        "rubber": rubber_report(profile),
        "flight_decay_scenarios": flight_decay_report(profile),
        "aimy": aimy_report(profile, args.native_cli, args.profile),
        "tt3d": tt3d_report(profile, args.native_cli, args.profile),
    }
    if args.require_data and not all(report[key]["available"] for key in ("aimy", "tt3d")):
        parser.error("Required flight data are unavailable; inspect dataset paths and numpy/h5py dependencies")
    if all(report[key]["available"] for key in ("aimy", "tt3d")):
        manifest = {key: report[key]["manifest"] for key in ("aimy", "tt3d")}
        digest = hashlib.sha256(json.dumps(manifest, sort_keys=True).encode()).hexdigest()
        expected = profile.get("calibration", {}).get("cohort_manifest_sha256")
        report["cohort_manifest_sha256"] = digest
        report["matches_fitted_cohort"] = digest == expected if expected else None
        if expected and digest != expected:
            parser.error("Prepared cohort differs from the fitted manifest; review input hashes/preparation before comparing metrics")
    output = Path(args.output)
    output.parent.mkdir(parents=True, exist_ok=True)
    output.write_text(json.dumps(report, indent=2) + "\n")
    summary = {"profile_id": profile["profile_id"],
               "matches_fitted_cohort": report.get("matches_fitted_cohort"),
               "flight_integrator": "Rust runtime" if args.native_cli else "Python approximation"}
    for key, evaluation_key in (("aimy", "evaluation"), ("tt3d", "zero_spin_hypothesis")):
        evaluation = report[key].get(evaluation_key, {})
        summary[key] = {part: evaluation.get(part) for part in ("train", "test")}
    print(json.dumps(summary, indent=2))
    print("Wrote", output)


if __name__ == "__main__":
    main()
