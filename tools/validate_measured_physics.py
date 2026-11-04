#!/usr/bin/env python3
"""Offline validation of the measured-v2 physics profile.

The report keeps fitting and holdout data separate:
  * table: TT3D raw vs eval split, plus PMC high-speed regression prior;
  * rubber: tt_rackets train-derived profile vs held-out test split;
  * aero: AIMY zero-spin trajectories (if h5py/numpy are available) and a
    spin-proxy curvature check.

This is a validation/reporting tool, not a runtime dependency. Run from the
project root:
    PYTHONPATH=.tools/pylibs python3 tools/validate_measured_physics.py
"""
from __future__ import annotations

import argparse
import csv
import json
import math
import statistics
from pathlib import Path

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


def sample_curve(points, values, x):
    if x <= points[0]:
        return values[0]
    for index in range(1, len(points)):
        if x <= points[index]:
            t = (x - points[index - 1]) / (points[index] - points[index - 1])
            return values[index - 1] + (values[index] - values[index - 1]) * t
    return values[-1]


def drag_cd(profile, speed, spin_ratio=0.0):
    rows = profile["aero_tables"]["drag_rows"]
    values = [sample_curve(row["spin_points"], row["cd_values"], spin_ratio) for row in rows]
    if speed <= rows[0]["speed"]:
        return values[0]
    for index in range(1, len(rows)):
        if speed <= rows[index]["speed"]:
            t = (speed - rows[index - 1]["speed"]) / (rows[index]["speed"] - rows[index - 1]["speed"])
            return values[index - 1] + (values[index] - values[index - 1]) * t
    tail = min(speed, 30.0)
    t = (tail - rows[-2]["speed"]) / (rows[-1]["speed"] - rows[-2]["speed"])
    return values[-2] + (values[-1] - values[-2]) * t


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
    # PMC 2017 derived points are a high-speed prior, not an independent raw set.
    result["pmc_prior"] = {
        str(speed): sample_curve(profile["table_speed_points"], profile["table_restitution_values"], speed)
        for speed in (10, 15, 20, 25, 30)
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
    result = {}
    all_scores = []
    for racket_id, preset_name in PRESET_FOR_RACKET.items():
        path = RUBBER_ROOT / "test" / f"racket_{racket_id:02d}.csv"
        if not path.exists():
            continue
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


def aimy_report(profile):
    if not AIMY_H5.exists():
        return {"available": False, "reason": "AIMY HDF5 not present"}
    try:
        import h5py
        import numpy as np
    except ImportError:
        return {"available": False, "reason": "h5py/numpy not installed"}
    handle = h5py.File(AIMY_H5, "r")
    group = handle["originals"]
    errors = []
    groups = {"zero": [], "low": [], "high": []}
    drag_per_cd = 0.5 * 1.225 * math.pi * BALL_RADIUS * BALL_RADIUS / 0.0027
    for key in group:
        dataset = group[key]
        launch = list(dataset["launch_param"][:])
        wheel_speeds = launch[2:]
        spread = (max(wheel_speeds) - min(wheel_speeds)) / max(1.0, statistics.mean(wheel_speeds))
        timestamps = list(dataset["time_stamps"][:])
        positions = [list(p) for p in dataset["positions"][:]]
        ends = [i for i, (t, p) in enumerate(zip(timestamps, positions)) if t > 0.05 and p[2] < 0.775]
        end = ends[0] if ends else len(timestamps)
        end = max(5, end - 3)  # leave the contact transient out of the fit
        start = 5
        if end - start < 35:
            continue
        ts = [t - timestamps[start] for t in timestamps[start:end]]
        points = positions[start:end]
        evaluation_count = min(40, len(ts))
        fit_count = min(15, evaluation_count)
        fitted = [np.polyfit(ts[:fit_count], [point[axis] for point in points[:fit_count]], 2)
                  for axis in range(3)]
        position = [float(fitted[axis][2]) for axis in range(3)]
        velocity = [float(fitted[axis][1]) for axis in range(3)]
        acceleration = [2.0 * float(fitted[axis][0]) for axis in range(3)]
        if spread < 0.02:
            # Simulate a stable zero-spin free-flight window (first ~0.2 s).
            predicted = []
            p = position[:]
            v = velocity[:]
            for index in range(evaluation_count):
                if index:
                    dt = ts[index] - ts[index - 1]
                    steps = max(1, math.ceil(dt / 0.001))
                    h = dt / steps
                    for _ in range(steps):
                        speed = math.sqrt(sum(x * x for x in v))
                        k = drag_per_cd * drag_cd(profile, speed)
                        v = [v[0] - v[0] * k * speed * h,
                             v[1] - v[1] * k * speed * h,
                             v[2] - v[2] * k * speed * h - 9.80665 * h]
                        p = [p[i] + v[i] * h for i in range(3)]
                predicted.append(p[:])
            error = math.sqrt(sum((predicted[i][j] - points[i][j]) ** 2
                                  for i in range(evaluation_count) for j in range(3))
                              / (3 * evaluation_count))
            if error < 0.2:
                errors.append(error)
        # Coarse spin proxy: horizontal acceleration from the same local fit.
        horizontal = math.sqrt(acceleration[0] ** 2 + acceleration[1] ** 2)
        bucket = "zero" if spread < 0.02 else ("low" if spread < 0.3 else "high")
        groups[bucket].append(horizontal)
    handle.close()
    return {
        "available": True,
        "zero_spin_n": len(errors),
        "zero_spin_position_rmse_median_m": statistics.median(errors) if errors else None,
        "zero_spin_position_rmse_p90_m": float(__import__("numpy").percentile(errors, 90)) if errors else None,
        "spin_proxy_horizontal_accel_median_m_s2": {
            name: (statistics.median(values) if values else None)
            for name, values in groups.items()
        },
    }


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--profile", default=str(ROOT / "physics_profiles" / "measured-v4.json"))
    parser.add_argument("--output", default=str(ROOT / "tests" / "results" / "measured-physics-validation.json"))
    args = parser.parse_args()
    profile = json.loads(Path(args.profile).read_text())
    report = {
        "schema_version": 1,
        "profile_id": profile["profile_id"],
        "table": table_report(profile),
        "rubber": rubber_report(profile),
        "flight_decay": flight_decay_report(profile),
        "aimy": aimy_report(profile),
    }
    output = Path(args.output)
    output.parent.mkdir(parents=True, exist_ok=True)
    output.write_text(json.dumps(report, indent=2) + "\n")
    print(json.dumps(report, indent=2))
    print("Wrote", output)


if __name__ == "__main__":
    main()
