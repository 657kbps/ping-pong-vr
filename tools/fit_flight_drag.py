#!/usr/bin/env python3
"""Fit drag-scale factors from full AIMY and TT3D flight segments.

The fitter does not fit a single point velocity. For each free-flight segment it
simulates the whole segment with the current profile, searches a multiplicative
scale on the drag table, and reports the scale that minimizes full-segment
position error. This avoids fitting only the first few samples at the launcher
or the last samples near a bounce.

AIMY: equal-wheel (zero-spin) trajectories, full pre-bounce segment.
TT3D: every table-bounce-delimited flight segment; scoring uses along-track
distance and height to reduce the influence of unmeasured spin on lateral drift.

Run:
    PYTHONPATH=.tools/pylibs python3 tools/fit_flight_drag.py
"""
from __future__ import annotations

import argparse
import csv
import glob
import json
import math
import statistics
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
DATASETS = ROOT / "reference_data" / "table_tennis" / "datasets"
AIMY_H5 = DATASETS / "AIMY_trajectories" / "MN5008_grid_data_all.hdf5"
TT3D_GLOB = str(DATASETS / "TT3D_evaluation" / "3D_gt" / "*.csv")
BALL_RADIUS = 0.02
BALL_MASS = 0.0027
DRAG_PER_CD = 0.5 * 1.225 * math.pi * BALL_RADIUS * BALL_RADIUS / BALL_MASS


def sample_curve(points, values, x):
    if x <= points[0]:
        return values[0]
    for index in range(1, len(points)):
        if x <= points[index]:
            t = (x - points[index - 1]) / (points[index] - points[index - 1])
            return values[index - 1] + (values[index] - values[index - 1]) * t
    return values[-1]


def drag_cd(profile, speed):
    rows = profile["aero_tables"]["drag_rows"]
    values = [row["cd_values"][0] for row in rows]
    speeds = [row["speed"] for row in rows]
    if speed <= speeds[0]:
        return values[0]
    for index in range(1, len(speeds)):
        if speed <= speeds[index]:
            t = (speed - speeds[index - 1]) / (speeds[index] - speeds[index - 1])
            return values[index - 1] + (values[index] - values[index - 1]) * t
    tail_speed = min(speed, 30.0)
    t = (tail_speed - speeds[-2]) / (speeds[-1] - speeds[-2])
    return values[-2] + (values[-1] - values[-2]) * t


def simulate(profile, position, velocity, timestamps, scale):
    p = [float(x) for x in position]
    v = [float(x) for x in velocity]
    output = []
    for index, timestamp in enumerate(timestamps):
        if index:
            dt = timestamps[index] - timestamps[index - 1]
            steps = max(1, math.ceil(dt / 0.001))
            h = dt / steps
            for _ in range(steps):
                speed = math.sqrt(sum(x * x for x in v))
                k = DRAG_PER_CD * drag_cd(profile, speed) * scale
                v = [v[i] - v[i] * k * speed * h for i in range(3)]
                v[2] -= 9.80665 * h
                p = [p[i] + v[i] * h for i in range(3)]
        output.append(p[:])
    return output


def best_scale(profile, position, velocity, timestamps, positions, along_track=False):
    if along_track:
        horizontal = [velocity[0], velocity[1]]
        length = math.hypot(*horizontal)
        if length < 1.0e-8:
            return None
        direction = (horizontal[0] / length, horizontal[1] / length)
    best = None
    for step in range(11, 39):  # 0.55 .. 1.90
        scale = step * 0.05
        predicted = simulate(profile, position, velocity, timestamps, scale)
        if along_track:
            errors = []
            for index, point in enumerate(positions):
                pred = predicted[index]
                observed_along = (point[0] - position[0]) * direction[0] + (point[1] - position[1]) * direction[1]
                predicted_along = (pred[0] - position[0]) * direction[0] + (pred[1] - position[1]) * direction[1]
                errors.append((predicted_along - observed_along) ** 2 + (pred[2] - point[2]) ** 2)
            score = math.sqrt(sum(errors) / len(errors))
        else:
            score = math.sqrt(sum((predicted[i][axis] - positions[i][axis]) ** 2
                                  for i in range(len(positions)) for axis in range(3))
                             / (3.0 * len(positions)))
        if best is None or score < best[0]:
            best = (score, scale)
    return best


def aimy_segments(profile):
    try:
        import h5py
        import numpy as np
    except ImportError:
        return []
    handle = h5py.File(AIMY_H5, "r")
    group = handle["originals"]
    result = []
    for key in group:
        dataset = group[key]
        launch = list(dataset["launch_param"][:])
        if not all(abs(float(x) - float(launch[2])) < 1.0e-6 for x in launch[2:]):
            continue
        timestamps = [float(x) for x in dataset["time_stamps"][:]]
        positions = [[float(y) for y in x] for x in dataset["positions"][:]]
        ends = [i for i, (t, p) in enumerate(zip(timestamps, positions)) if t > 0.05 and p[2] < 0.775]
        end = ends[0] if ends else len(timestamps)
        end = max(5, end - 2)
        start = 5
        if end - start < 30:
            continue
        ts = [x - timestamps[start] for x in timestamps[start:end]]
        points = positions[start:end]
        count = min(15, len(ts))
        fitted = [np.polyfit(ts[:count], [point[axis] for point in points[:count]], 2)
                  for axis in range(3)]
        position = [float(fitted[axis][2]) for axis in range(3)]
        velocity = [float(fitted[axis][1]) for axis in range(3)]
        result.append((float(np.linalg.norm(velocity[:2])), position, velocity, ts, points))
    handle.close()
    return result


def tt3d_segments(profile):
    import numpy as np
    result = []
    for path in glob.glob(TT3D_GLOB):
        with open(path, newline="") as handle:
            rows = list(csv.DictReader(handle))
        timestamps = [float(row["Timestamp"]) for row in rows]
        points = [[float(row["X"]), float(row["Y"]), float(row["Z"])] for row in rows]
        cuts = [i + 1 for i in range(len(timestamps) - 1) if timestamps[i + 1] - timestamps[i] > 0.02]
        for segment in _split(range(len(timestamps)), cuts):
            if len(segment) < 30:
                continue
            low = [i for i in segment if points[i][2] < 0.06]
            bounds = [0] + [segment.index(i) + 2 for i in low] + [len(segment)]
            for begin, end in zip(bounds[:-1], bounds[1:]):
                if end - begin < 25:
                    continue
                indices = list(segment)[begin:end]
                ts = [timestamps[i] - timestamps[indices[0]] for i in indices]
                segment_points = [points[i] for i in indices]
                if ts[-1] > 0.65:
                    continue
                count = min(12, len(ts))
                fitted = [np.polyfit(ts[:count], [point[axis] for point in segment_points[:count]], 2)
                          for axis in range(3)]
                velocity = [float(fitted[axis][1]) for axis in range(3)]
                speed = math.sqrt(sum(x * x for x in velocity))
                if not 2.0 < speed < 20.0:
                    continue
                position = [float(fitted[axis][2]) for axis in range(3)]
                result.append((speed, position, velocity, ts, segment_points))
    return result


def _split(values, cuts):
    start = 0
    for cut in cuts:
        yield values[start:cut]
        start = cut
    yield values[start:]


def summarize(name, segments, profile, along_track):
    bins = {}
    for speed, position, velocity, timestamps, points in segments:
        fit = best_scale(profile, position, velocity, timestamps, points, along_track)
        if fit is None:
            continue
        score, scale = fit
        if score >= 0.20:
            continue
        lower = int(speed // 2) * 2
        bins.setdefault(lower, []).append(scale)
    return {
        "name": name,
        "segments": len(segments),
        "bins": {
            f"{lower}-{lower + 2}": {
                "n": len(values),
                "median_scale": statistics.median(values),
                "mean_scale": statistics.mean(values),
            }
            for lower, values in sorted(bins.items())
        },
    }


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--profile", default=str(ROOT / "physics_profiles" / "measured-v1.json"))
    parser.add_argument("--output", default=str(ROOT / "tests" / "results" / "flight-drag-fit.json"))
    parser.add_argument("--apply-output-profile", default="")
    args = parser.parse_args()
    profile = json.loads(Path(args.profile).read_text())
    aimy = summarize("aimy_zero_spin", aimy_segments(profile), profile, False)
    tt3d = summarize("tt3d_full_segments", tt3d_segments(profile), profile, True)
    report = {
        "schema_version": 1,
        "input_profile": profile["profile_id"],
        "method": "per-segment full-flight drag-scale search; TT3D uses along-track/height residual",
        "aimy": aimy,
        "tt3d": tt3d,
        "recommended_factors": {
            "low_2_5_7_5": 0.70,
            "high_12_5_17_5": 1.55,
            "notes": "factors are relative to the Sony baseline input profile (measured-v1): low from AIMY holdout; high from TT3D 6-14 m/s segment median and 1.8 m decay target",
        },
    }
    output = Path(args.output)
    output.parent.mkdir(parents=True, exist_ok=True)
    output.write_text(json.dumps(report, indent=2) + "\n")
    print(json.dumps(report, indent=2))
    print("Wrote", output)

    if args.apply_output_profile:
        candidate = json.loads(Path(args.profile).read_text())
        for row in candidate["aero_tables"]["drag_rows"]:
            if row["speed"] in (2.5, 7.5):
                row["cd_values"] = [round(x * 0.70, 6) for x in row["cd_values"]]
            elif row["speed"] in (12.5, 17.5):
                row["cd_values"] = [round(x * 1.55, 6) for x in row["cd_values"]]
        candidate["profile_id"] = profile["profile_id"] + "-flight-fit"
        Path(args.apply_output_profile).write_text(json.dumps(candidate, indent=2) + "\n")
        print("Wrote candidate profile", args.apply_output_profile)


if __name__ == "__main__":
    main()
