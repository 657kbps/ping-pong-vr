"""Shared, offline flight preparation and scoring (Z up, metres/seconds).

No sample is selected using a candidate model's residual. Whole launch settings
(AIMY) or recordings (TT3D) stay in one deterministic split. The manifest records
accepted IDs and input hashes so fitting and validation use the same cohort.
"""
from __future__ import annotations

import csv
import hashlib
import json
import math
import subprocess
import tempfile
from collections import Counter
from dataclasses import dataclass
from pathlib import Path

import numpy as np

ROOT = Path(__file__).resolve().parents[1]
DATASETS = ROOT / "reference_data/table_tennis/datasets"
DRAG_PER_CD = 0.5 * 1.225 * math.pi * 0.02 ** 2 / 0.0027
SPLIT_VERSION = "flight-groups-v1"
PREPARATION_VERSION = "free-flight-v1"


@dataclass
class Flight:
    id: str
    group: str
    split: str
    times: np.ndarray
    points: np.ndarray
    position: np.ndarray
    velocity: np.ndarray
    prefix_count: int

    @property
    def speed(self):
        return float(np.linalg.norm(self.velocity))


def split_for(group):
    digest = hashlib.sha256(f"{SPLIT_VERSION}:{group}".encode()).digest()
    return "test" if int.from_bytes(digest[:8], "big") % 5 == 0 else "train"


def fingerprint(path):
    digest = hashlib.sha256()
    with Path(path).open("rb") as handle:
        for block in iter(lambda: handle.read(1024 * 1024), b""):
            digest.update(block)
    return digest.hexdigest()


def sample_curve(points, values, x):
    return float(np.interp(x, points, values))


def drag_cd(profile, speed, spin_ratio=0.0):
    if not profile.get("aero_tables"):
        return sample_curve(profile["drag_speed_points"], profile["drag_speed_values"], speed) / DRAG_PER_CD
    rows = profile["aero_tables"]["drag_rows"]
    values = [sample_curve(r["spin_points"], r["cd_values"], spin_ratio) for r in rows]
    speeds = [r["speed"] for r in rows]
    if speed <= speeds[-1] or speeds[-1] >= 30.0:
        return sample_curve(speeds, values, speed)
    t = (min(speed, 30.0) - speeds[-2]) / (speeds[-1] - speeds[-2])
    return max(0.0, values[-2] + (values[-1] - values[-2]) * t)


def scaled_profile(profile, low_scale):
    """Scale the observed low-speed rows only; retain the high-speed prior."""
    candidate = json.loads(json.dumps(profile))
    for row in candidate["aero_tables"]["drag_rows"]:
        if row["speed"] <= 7.5:
            row["cd_values"] = [round(x * low_scale, 8) for x in row["cd_values"]]
    return candidate


def simulate(profile, flight):
    # Same semi-implicit <=1 ms integration as the runtime, zero spin. This is a
    # zero-spin hypothesis for TT3D, not a reconstruction of its unknown spin.
    p, v = flight.position.tolist(), flight.velocity.tolist()
    output = [p[:]]
    if profile.get("aero_tables"):
        rows = profile["aero_tables"]["drag_rows"]
        speeds = [r["speed"] for r in rows]
        values = [sample_curve(r["spin_points"], r["cd_values"], 0.0) * DRAG_PER_CD for r in rows]
    else:
        speeds, values = profile["drag_speed_points"], profile["drag_speed_values"]

    def coefficient(speed):
        if speed <= speeds[0]:
            return values[0]
        for i in range(1, len(speeds)):
            if speed <= speeds[i]:
                t = (speed - speeds[i - 1]) / (speeds[i] - speeds[i - 1])
                return values[i - 1] + (values[i] - values[i - 1]) * t
        if not profile.get("aero_tables") or speeds[-1] >= 30.0:
            return values[-1]
        t = (min(speed, 30.0) - speeds[-2]) / (speeds[-1] - speeds[-2])
        return max(0.0, values[-2] + (values[-1] - values[-2]) * t)

    for dt in np.diff(flight.times):
        steps = max(1, math.ceil(float(dt) / 0.001))
        h = float(dt) / steps
        for _ in range(steps):
            speed = math.sqrt(sum(x * x for x in v))
            decay = coefficient(speed) * speed * h
            v = [x - x * decay for x in v]
            v[2] -= 9.80665 * h
            p = [p[i] + v[i] * h for i in range(3)]
        output.append(p[:])
    return np.asarray(output)


def flight_errors(profile, flight, predicted=None):
    residual = (simulate(profile, flight) if predicted is None else predicted) - flight.points
    # Score only future samples, disjoint from the initial-state fit window.
    residual = residual[flight.prefix_count:]
    horizontal = flight.velocity[:2]
    direction = horizontal / max(float(np.linalg.norm(horizontal)), 1e-12)
    return {
        "id": flight.id, "split": flight.split, "initial_speed_m_s": flight.speed,
        "duration_s": float(flight.times[-1]),
        "position_rmse_m": float(np.sqrt(np.mean(np.sum(residual ** 2, axis=1)))),
        "along_track_rmse_m": float(np.sqrt(np.mean((residual[:, :2] @ direction) ** 2))),
        "height_rmse_m": float(np.sqrt(np.mean(residual[:, 2] ** 2))),
    }


def metrics(rows):
    result = {"n": len(rows)}
    for key in ("position_rmse_m", "along_track_rmse_m", "height_rmse_m"):
        values = [r[key] for r in rows]
        result[key] = ({"median": float(np.median(values)), "p90": float(np.percentile(values, 90)),
                        "max": max(values)} if values else None)
    return result


def native_rollouts(flights, native_cli, profile_path):
    """Call the exact runtime integrator; Python only transforms/compares data."""
    def y_up(vector):
        return [float(vector[0]), float(vector[2]), -float(vector[1])]

    if not flights:
        return []
    expected_profile_id = json.loads(Path(profile_path).read_text())["profile_id"]
    request = {"schema_version": 1, "flights": [
        {"id": f.id, "initial": {"position": y_up(f.position), "velocity": y_up(f.velocity),
                                  "spin": [0.0, 0.0, 0.0]}, "times": f.times.tolist()}
        for f in flights
    ]}
    results = ROOT / "tests/results"
    results.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix="flight-rollout-", dir=results) as directory:
        input_path, output_path = Path(directory) / "input.json", Path(directory) / "output.json"
        input_path.write_text(json.dumps(request, allow_nan=False))
        try:
            subprocess.run([str(Path(native_cli).resolve()), "rollout", "--input", str(input_path),
                            "--profile", str(Path(profile_path).resolve()), "--output", str(output_path)],
                           check=True, capture_output=True, text=True, timeout=120)
        except subprocess.CalledProcessError as error:
            raise RuntimeError(f"Native flight rollout failed: {error.stderr.strip()}") from error
        response = json.loads(output_path.read_text())
    if response.get("schema_version") != 1:
        raise ValueError("Native rollout returned an unsupported schema_version")
    if response.get("profile_id") != expected_profile_id:
        raise ValueError("Native rollout profile_id does not match the requested profile")
    if len(response["flights"]) != len(flights):
        raise ValueError("Native rollout returned the wrong number of flights")
    predictions = []
    for flight, row in zip(flights, response["flights"]):
        if row["id"] != flight.id or len(row["states"]) != len(flight.times):
            raise ValueError("Native rollout flight IDs or sample counts do not match")
        positions = np.asarray([state["position"] for state in row["states"]])
        if positions.shape != flight.points.shape or not np.all(np.isfinite(positions)):
            raise ValueError("Native rollout produced invalid positions")
        predictions.append(positions[:, [0, 2, 1]] * [1.0, -1.0, 1.0])
    return predictions


def evaluate(profile, flights, native_cli=None, profile_path=None):
    predictions = native_rollouts(flights, native_cli, profile_path) if native_cli else [None] * len(flights)
    rows = [flight_errors(profile, flight, predicted) for flight, predicted in zip(flights, predictions)]
    result = {part: metrics([r for r in rows if r["split"] == part]) for part in ("train", "test")}
    result["integrator"] = "Rust runtime integrate_flight" if native_cli else "Python semi-implicit zero-spin approximation"
    result["speed_bins"] = {
        f"{lower}-{lower + 2}": {
            part: metrics([r for r in rows if r["split"] == part and lower <= r["initial_speed_m_s"] < lower + 2])
            for part in ("train", "test")
        } for lower in sorted({int(r["initial_speed_m_s"] // 2) * 2 for r in rows})
    }
    result["per_flight"] = rows
    return result


def _prepare(identifier, group, times, points, rejected):
    if len(times) < 32:
        rejected["too_few_samples"] += 1
        return None
    times = np.asarray(times, dtype=float)
    points = np.asarray(points, dtype=float)
    if not np.all(np.isfinite(times)) or not np.all(np.isfinite(points)):
        rejected["nonfinite"] += 1
        return None
    times = times - times[0]
    if np.any(np.diff(times) <= 0.0) or np.any(np.diff(times) > 0.02):
        rejected["invalid_timing_or_gap"] += 1
        return None
    if not 0.15 <= times[-1] <= 0.65:
        rejected["duration_outside_0.15_0.65_s"] += 1
        return None
    prefix = 15
    fitted = np.polyfit(times[:prefix], points[:prefix], 2)
    position, velocity = fitted[2], fitted[1]
    fit_error = np.sqrt(np.mean(np.sum((np.polyval(fitted, times[:prefix, None]) - points[:prefix]) ** 2, axis=1)))
    # Camera consistency thresholds fixed in advance, independent of drag/profile.
    if fit_error > 0.015:
        rejected["initial_tracking_residual_above_15mm"] += 1
        return None
    if not 1.0 <= np.linalg.norm(velocity) <= 30.0:
        rejected["initial_speed_outside_1_30_m_s"] += 1
        return None
    if np.any(np.linalg.norm(np.diff(points, axis=0), axis=1) / np.diff(times) > 50.0):
        rejected["tracking_speed_spike_above_50_m_s"] += 1
        return None
    return Flight(identifier, group, split_for(group), times, points, position, velocity, prefix)


def load_aimy(path=None):
    import h5py
    path = Path(path or DATASETS / "AIMY_trajectories/MN5008_grid_data_all.hdf5")
    rejected = Counter()
    flights = []
    with h5py.File(path, "r") as handle:
        for key in sorted(handle["originals"], key=lambda x: int(x)):
            dataset = handle["originals"][key]
            launch = np.asarray(dataset["launch_param"][:], dtype=float)
            if not np.allclose(launch[2:], launch[2], rtol=0, atol=1e-6):
                rejected["unequal_wheels_no_spin_truth"] += 1
                continue
            times = np.asarray(dataset["time_stamps"][:], dtype=float)
            points = np.asarray(dataset["positions"][:], dtype=float)
            # AIMY uses floor-origin Z; table is 0.76 m and the ball centre
            # touches near 0.78 m. A 0.775 cut misses bounces with tracking noise.
            # Exclude a 4 cm centre-height buffer above contact, as in TT3D.
            contacts = np.flatnonzero((times > 0.05) & (points[:, 2] < 0.82))
            end = int(contacts[0]) - 3 if len(contacts) else len(times) - 3
            start = 5  # launcher transient; trim the contact interval too
            end = min(end, start + int(np.searchsorted(times[start:] - times[start], 0.65, side="right")))
            group = "aimy:" + ",".join(format(x, ".9g") for x in launch)
            flight = _prepare(f"aimy:{key}", group, times[start:end], points[start:end], rejected)
            if flight is not None:
                flights.append(flight)
    return flights, _manifest(flights, rejected, {path.name: fingerprint(path)})


def _runs(mask):
    start = None
    for index, value in enumerate([*mask, False]):
        if value and start is None:
            start = index
        elif not value and start is not None:
            yield start, index
            start = None


def load_tt3d(directory=None):
    directory = Path(directory or DATASETS / "TT3D_evaluation/3D_gt")
    paths = sorted(directory.glob("*.csv"))
    if not paths:
        raise FileNotFoundError(f"TT3D ground truth missing: {directory}")
    flights, rejected, hashes = [], Counter(), {}
    for path in paths:
        hashes[path.name] = fingerprint(path)
        with path.open(newline="") as handle:
            rows = list(csv.DictReader(handle))
        times = np.asarray([float(r["Timestamp"]) for r in rows])
        points = np.asarray([[float(r[a]) for a in "XYZ"] for r in rows])
        # Every low-height interval is excluded, rather than cutting after a
        # bounce and accidentally leaving incoming contact samples in a flight.
        safe = np.all(np.isfinite(points), axis=1) & (points[:, 2] >= 0.06)
        for i, dt in enumerate(np.diff(times)):
            if not 0.0 < dt <= 0.02:
                safe[max(0, i - 2):i + 4] = False
        # Detect racket reversals above the table using observed secant velocities.
        for i in range(3, len(times) - 3):
            before_dt, after_dt = times[i] - times[i - 3], times[i + 3] - times[i]
            if before_dt <= 0 or after_dt <= 0:
                continue
            before = (points[i] - points[i - 3]) / before_dt
            after = (points[i + 3] - points[i]) / after_dt
            if np.dot(before, after) < 0.5 * np.linalg.norm(before) * np.linalg.norm(after) and np.linalg.norm(after - before) > 3.0:
                safe[i - 3:i + 4] = False
        for index, (start, end) in enumerate(_runs(safe)):
            start, end = start + 3, end - 3
            if end <= start:
                rejected["contact_or_gap_fragment"] += 1
                continue
            group = f"tt3d:{path.stem}"
            flight = _prepare(f"{group}:{index}", group, times[start:end], points[start:end], rejected)
            if flight is not None:
                flights.append(flight)
    return flights, _manifest(flights, rejected, hashes)


def _manifest(flights, rejected, hashes):
    return {"preparation_version": PREPARATION_VERSION, "split_version": SPLIT_VERSION,
            "split_rule": "sha256(version:group) first 64 bits modulo 5 == 0 -> test",
            "input_sha256": hashes, "rejected_by_reason": dict(sorted(rejected.items())),
            "accepted": [{"id": f.id, "group": f.group, "split": f.split,
                          "samples": len(f.times), "duration_s": float(f.times[-1])} for f in flights]}


def projected_drag(flights):
    """Spin-independent diagnostic: (a-g).v = -k|v|^3 in the ideal model.

    Local cubic smoothing suppresses raw differentiation noise; this is only a
    diagnostic because hidden contacts and camera errors also bias derivatives.
    """
    rows = []
    for flight in flights:
        estimates, speeds = [], []
        for i in range(7, len(flight.times) - 7, 4):
            ts = flight.times[i - 7:i + 8] - flight.times[i]
            coefficients = np.polyfit(ts, flight.points[i - 7:i + 8], 3)
            v, a = coefficients[2], 2 * coefficients[1]
            speed = float(np.linalg.norm(v))
            a[2] += 9.80665
            if speed > 1.0:
                estimates.append(float(-np.dot(a, v) / speed ** 3 / DRAG_PER_CD))
                speeds.append(speed)
        if estimates:
            rows.append({"id": flight.id, "split": flight.split,
                         "speed_m_s": float(np.median(speeds)), "cd": float(np.median(estimates))})
    return {"method": "local cubic, 15 samples; CD=-((a-g).v)/(|v|^3*DRAG_PER_CD)",
            "limitations": "diagnostic only, sensitive to tracking and hidden contacts; no spin-ratio identification",
            "per_flight": rows}
