#!/usr/bin/env python3
"""Fit AIMY low-speed drag on a deterministic training split.

Outputs a complete candidate profile plus an auditable cohort/split manifest.
TT3D and the 1.8 m literature summary are diagnostics, never optimization targets:
TT3D has no measured spin and the summary has no matching initial conditions.
Run: PYTHONPATH=.tools/pylibs python3 tools/fit_flight_drag.py
"""
from __future__ import annotations

import argparse
import hashlib
import json
import math
from pathlib import Path

import numpy as np

try:
    from .measured_flight import (ROOT, evaluate, flight_errors, load_aimy, load_tt3d,
                                  projected_drag, scaled_profile)
except ImportError:
    from measured_flight import (ROOT, evaluate, flight_errors, load_aimy, load_tt3d,
                                 projected_drag, scaled_profile)

PMC_URL = "https://pmc.ncbi.nlm.nih.gov/articles/PMC5304273/#j_hukin-2017-0004_fig_001"


def pmc_plastic_restitution(speed_m_s):
    # Figure 1 red (plastic) line; x is km/h. The paper prose swaps the
    # material labels. Its smash example (28 -> 23.5 km/h) agrees with the figure.
    return 1.0002 - 0.0058 * 3.6 * speed_m_s


def corrected_table(profile):
    profile["table_speed_points"] = [0.0, 2.0, 5.0, 7.5, 10.0]
    profile["table_restitution_values"] = [0.9, 0.92] + [round(pmc_plastic_restitution(v), 6) for v in (5, 7.5, 10)]
    profile["table_friction_values"] = [0.25] * 5
    # Runtime holds the endpoint above 10 m/s. There is no independent measured
    # normal-impact coverage at 15-30 m/s in this reference package.


def objective(profile, flights):
    if not flights:
        raise ValueError("No training flights available; refusing to emit a fitted profile")
    # Huber on per-flight 3D position RMS (metres). Equal flight weights prevent
    # long recordings dominating. Large errors remain in both loss and reports.
    errors = np.asarray([flight_errors(profile, f)["position_rmse_m"] for f in flights])
    delta = 0.03
    return float(np.mean(np.where(errors <= delta, 0.5 * errors ** 2, delta * (errors - 0.5 * delta))))


def fit_low_drag(base, flights):
    train = [f for f in flights if f.split == "train"]
    search = []
    for factor in np.linspace(0.5, 1.5, 21):
        loss = objective(scaled_profile(base, float(factor)), train)
        search.append({"factor": round(float(factor), 4), "training_huber_loss_m2": loss})
    winner = min(search, key=lambda row: (row["training_huber_loss_m2"], abs(row["factor"] - 1.0)))
    return winner["factor"], search


def build_candidate(base, contacts, factor, profile_id, manifest):
    # Air fitting must not silently revert already validated rubber parameters
    # when the aerodynamic prior is an older profile version.
    candidate = json.loads(json.dumps(contacts))
    air = scaled_profile(base, factor)
    for key in ("aero_tables", "drag_speed_points", "magnus_speed_points", "magnus_speed_values",
                "magnus_coeff", "magnus_spin_ratio_knee", "magnus_saturation_floor"):
        candidate[key] = air[key]
    candidate["profile_id"] = profile_id
    corrected_table(candidate)
    # Retain meaningful zero-spin references for tools without aero_tables.
    try:
        from .measured_flight import DRAG_PER_CD, drag_cd
    except ImportError:
        from measured_flight import DRAG_PER_CD, drag_cd
    candidate["drag_speed_values"] = [round(DRAG_PER_CD * drag_cd(candidate, speed), 8)
                                      for speed in candidate["drag_speed_points"]]
    digest = hashlib.sha256(json.dumps(manifest, sort_keys=True).encode()).hexdigest()
    candidate["calibration"] = {
        "status": "measurement-derived-v5", "version": 5,
        "provenance": "Sony AI CD/CM prior; AIMY equal-wheel low-speed drag training fit; TT3D flight diagnostics and low-speed table COR; tt_rackets train-derived rubber with official test split.",
        "fit_tool": "tools/fit_flight_drag.py",
        "base_profile_id": base["profile_id"],
        "contact_profile_id": contacts["profile_id"],
        "contact_profile_sha256": hashlib.sha256(json.dumps(contacts, sort_keys=True).encode()).hexdigest(),
        "low_speed_drag_factor": factor,
        "high_speed_drag_factor": 1.0,
        "cohort_manifest_sha256": digest,
        "table_source": {"url": PMC_URL, "material": "plastic (red line in Figure 1)",
                         "figure_velocity_unit": "km/h", "e0": 1.0002, "slope_per_m_s": -0.02088,
                         "use_range_m_s": [5.0, 10.0], "above_range": "hold e(10); unvalidated",
                         "low_speed": "retain TT3D anchors e(0)=0.90,e(2)=0.92; blend 2-5 m/s"},
        "limitations": "The deterministic split is reproducible, not a fresh external acquisition: these public datasets were inspected in earlier development. Equal wheels are a zero-spin proxy, not spin truth. TT3D has unknown spin; its zero-spin rollouts and projected CD are diagnostics only. High-speed CD/CM and spin decay remain literature priors. The ISBS 1.8 m summary is not fitted. Table normal impacts above 10 m/s are not validated.",
    }
    return candidate


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--profile", default=str(ROOT / "physics_profiles/measured-v1.json"), help="Unscaled aerodynamic prior")
    parser.add_argument("--contact-profile", default=str(ROOT / "physics_profiles/measured-v4.json"), help="Preserve validated rubber and spin-decay parameters from this profile")
    parser.add_argument("--output", default=str(ROOT / "tests/results/flight-drag-fit.json"))
    parser.add_argument("--apply-output-profile", default="")
    parser.add_argument("--profile-id", default="measured-v5")
    args = parser.parse_args()
    base = json.loads(Path(args.profile).read_text())
    contacts = json.loads(Path(args.contact_profile).read_text())
    inputs = {Path(args.profile).resolve(), Path(args.contact_profile).resolve()}
    outputs = [Path(args.output).resolve()]
    if args.apply_output_profile:
        outputs.append(Path(args.apply_output_profile).resolve())
    if any(path in inputs for path in outputs) or len(set(outputs)) != len(outputs):
        parser.error("Input profiles, report and candidate must use distinct paths")
    aimy, aimy_manifest = load_aimy()
    tt3d, tt3d_manifest = load_tt3d()
    manifest = {"aimy": aimy_manifest, "tt3d": tt3d_manifest}
    factor, search = fit_low_drag(base, aimy)
    candidate = build_candidate(base, contacts, factor, args.profile_id, manifest)
    report = {
        "schema_version": 2, "input_profile": base["profile_id"], "candidate_profile": candidate,
        "method": "training-only Huber grid search on AIMY future 3D positions; fixed high-speed Sony prior",
        "metric": "3D Euclidean position RMSE on samples after the 15-sample initial-state prefix; no residual-based exclusions",
        "training_search": search, "fitted_low_speed_factor": factor,
        "manifest": manifest,
        "aimy": {"baseline": evaluate(base, aimy), "candidate": evaluate(candidate, aimy)},
        "tt3d": {"baseline_zero_spin_hypothesis": evaluate(base, tt3d),
                 "candidate_zero_spin_hypothesis": evaluate(candidate, tt3d),
                 "projected_drag_diagnostic": projected_drag(tt3d)},
    }
    output = Path(args.output)
    output.parent.mkdir(parents=True, exist_ok=True)
    output.write_text(json.dumps(report, indent=2, allow_nan=False) + "\n")
    print(json.dumps({"fitted_low_speed_factor": factor,
                      "aimy_train": report["aimy"]["candidate"]["train"],
                      "aimy_test": report["aimy"]["candidate"]["test"],
                      "report": str(output)}, indent=2))
    if args.apply_output_profile:
        Path(args.apply_output_profile).write_text(json.dumps(candidate, indent=4, allow_nan=False) + "\n")
        print("Wrote candidate profile", args.apply_output_profile)


if __name__ == "__main__":
    main()
