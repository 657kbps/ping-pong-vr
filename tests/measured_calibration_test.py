"""Offline calibration regression; needs numpy/h5py, no external recording files."""
import copy
import csv
import json
import os
import sys
import tempfile
import unittest
from collections import Counter
from pathlib import Path
from unittest.mock import patch

import numpy as np

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))
from tools.fit_flight_drag import build_candidate, corrected_table, fit_low_drag, pmc_plastic_restitution
from tools.measured_flight import (Flight, _prepare, drag_cd, evaluate, flight_errors,
                                   load_aimy, load_tt3d, native_rollouts, scaled_profile, simulate, split_for)
from tools import validate_measured_physics as validation


class MeasuredCalibrationTests(unittest.TestCase):
    def setUp(self):
        self.base = json.loads((ROOT / "physics_profiles/measured-v1.json").read_text())

    def flight(self, identifier="synthetic", split="train"):
        times = np.arange(0.0, 0.251, 0.005)
        flight = Flight(identifier, identifier, split, times, np.zeros((len(times), 3)),
                        np.array([0., 0., 1.5]), np.array([5., 0.2, 0.]), 15)
        flight.points = simulate(scaled_profile(self.base, 0.8), flight)
        return flight

    @unittest.skipUnless(os.environ.get("NATIVE_PHYSICS_CLI"), "set NATIVE_PHYSICS_CLI to verify the Rust runtime integrator")
    def test_python_flight_matches_exact_native_runtime_on_full_trajectories(self):
        path = ROOT / "physics_profiles/measured-v5.json"
        profile = json.loads(path.read_text())
        flights = [self.flight(str(speed)) for speed in (3., 6., 15., 28.)]
        for flight, speed in zip(flights, (3., 6., 15., 28.)):
            flight.velocity[0] = speed
        native = native_rollouts(flights, os.environ["NATIVE_PHYSICS_CLI"], path)
        for flight, predicted in zip(flights, native):
            np.testing.assert_allclose(predicted, simulate(profile, flight), rtol=0, atol=1e-10)

    def test_native_response_must_match_profile_and_schema(self):
        profile_path = ROOT / "physics_profiles/measured-v1.json"
        profile_id = self.base["profile_id"]
        for schema, identity, message in ((2, profile_id, "schema_version"), (1, "wrong-profile", "profile_id")):
            def fake_run(command, **_kwargs):
                destination = Path(command[command.index("--output") + 1])
                destination.write_text(json.dumps({"schema_version": schema, "profile_id": identity, "flights": []}))
            with self.subTest(schema=schema, profile=identity), patch("tools.measured_flight.subprocess.run", fake_run):
                with self.assertRaisesRegex(ValueError, message):
                    native_rollouts([self.flight()], "unused-native-cli", profile_path)

    def test_missing_official_rubber_subset_cannot_pass_validation(self):
        with tempfile.TemporaryDirectory() as directory:
            directory = Path(directory)
            (directory / "test").mkdir()
            for racket in (1, 2, 3, 4):
                (directory / "test" / f"racket_{racket:02d}.csv").write_text("")
            with patch.object(validation, "RUBBER_ROOT", directory):
                with self.assertRaisesRegex(FileNotFoundError, "racket_09.csv"):
                    validation.rubber_report(self.base)

    def test_tt3d_recording_keeps_contacts_gaps_and_reversals_outside_flights(self):
        times = np.arange(0., 1.801, 0.005)
        points = np.column_stack((np.where(times <= 0.9, 5. * times, 9. - 5. * times),
                                  np.zeros(len(times)), np.full(len(times), 0.4)))
        points[(times >= 0.4) & (times <= 0.42), 2] = 0.03
        times[times >= 1.2] += 0.1
        with tempfile.TemporaryDirectory() as directory:
            with (Path(directory) / "one-recording.csv").open("w", newline="") as handle:
                writer = csv.writer(handle)
                writer.writerow(["Timestamp", "X", "Y", "Z"])
                writer.writerows(np.column_stack((times, points)))
            flights, _ = load_tt3d(directory)
        self.assertGreaterEqual(len(flights), 3)
        self.assertEqual({f.group for f in flights}, {"tt3d:one-recording"})
        self.assertEqual(len({f.split for f in flights}), 1)
        for flight in flights:
            self.assertTrue(np.all(flight.points[:, 2] >= 0.06))
            self.assertLessEqual(np.max(np.diff(flight.times)), 0.02)
            dx = np.diff(flight.points[:, 0])
            self.assertTrue(np.all(dx >= 0.) or np.all(dx <= 0.))

    def test_aero_fit_preserves_validated_contact_parameters(self):
        contacts = json.loads((ROOT / "physics_profiles/measured-v4.json").read_text())
        candidate = build_candidate(self.base, contacts, 0.8, "test", {})
        self.assertEqual(candidate["rubber_presets"], contacts["rubber_presets"])
        self.assertEqual(candidate["spin_decay"], contacts["spin_decay"])
        self.assertEqual(candidate["aero_tables"]["magnus_rows"], self.base["aero_tables"]["magnus_rows"])
        self.assertAlmostEqual(drag_cd(candidate, 15.0), drag_cd(self.base, 15.0))

    def test_optimizer_recovers_training_factor_and_never_reads_test_positions(self):
        train = self.flight()
        test = self.flight("test", "test")
        first, _ = fit_low_drag(self.base, [train, test])
        self.assertAlmostEqual(first, 0.8)
        test.points += 100.0
        second, _ = fit_low_drag(self.base, [train, test])
        self.assertEqual(first, second)
        with self.assertRaises(ValueError):
            fit_low_drag(self.base, [test])

    def test_initial_state_prefix_is_disjoint_from_scoring_and_failures_are_retained(self):
        flight = self.flight()
        profile = scaled_profile(self.base, 0.8)
        flight.points[:15] += 10.0
        self.assertLess(flight_errors(profile, flight)["position_rmse_m"], 1e-10)
        flight.points[15:] += 1.0
        report = evaluate(profile, [flight])
        self.assertEqual(report["train"]["n"], 1)
        self.assertAlmostEqual(report["train"]["position_rmse_m"]["median"], 3 ** 0.5)

    def test_group_split_is_deterministic_and_not_input_order_dependent(self):
        groups = [f"launch:{i}" for i in range(200)]
        first = {g: split_for(g) for g in groups}
        self.assertEqual(first, {g: split_for(g) for g in reversed(groups)})
        self.assertGreater(sum(s == "test" for s in first.values()), 20)
        self.assertLess(sum(s == "test" for s in first.values()), 60)

    def test_preparation_rejects_gaps_without_consulting_profile(self):
        flight = self.flight()
        rejected = Counter()
        accepted = _prepare("a", "a", flight.times, flight.points, rejected)
        self.assertIsNotNone(accepted)
        times = flight.times.copy()
        times[25:] += 0.1
        self.assertIsNone(_prepare("b", "b", times, flight.points, rejected))
        self.assertEqual(rejected["invalid_timing_or_gap"], 1)

    def test_pmc_uses_plastic_figure_line_in_kmh_and_holds_unmeasured_tail(self):
        # Figure 1: plastic e=1.0002-0.0058*x, x in km/h.
        self.assertAlmostEqual(pmc_plastic_restitution(28 / 3.6), 0.8378)
        self.assertAlmostEqual(pmc_plastic_restitution(10.0), 0.7914)
        profile = copy.deepcopy(self.base)
        corrected_table(profile)
        self.assertEqual(profile["table_restitution_values"][-1], 0.7914)
        self.assertEqual(profile["table_speed_points"][-1], 10.0)

    def test_shared_drag_has_nonnegative_tail_and_retains_high_speed_prior(self):
        candidate = scaled_profile(self.base, 0.75)
        self.assertEqual(candidate["aero_tables"]["drag_rows"][2:], self.base["aero_tables"]["drag_rows"][2:])
        rows = candidate["aero_tables"]["drag_rows"]
        rows[-2]["cd_values"] = [0.8] * 6
        rows[-1]["cd_values"] = [0.2] * 6
        self.assertEqual(drag_cd(candidate, 30.0), 0.0)
        rows[-2]["speed"], rows[-1]["speed"] = 30., 40.
        self.assertAlmostEqual(drag_cd(candidate, 42.), 0.2)

    def test_aimy_contact_buffer_excludes_bounces_above_old_0775_threshold(self):
        # The old cut missed a real ball-centre bounce at Z=.78. Use an HDF5
        # fixture to exercise the actual loader, not just a threshold helper.
        import h5py
        times = np.arange(0., 0.501, 0.005)
        z = 1.1 - 0.32 * np.minimum(times / 0.3, 1.)
        z[times > 0.3] = 0.78 + (times[times > 0.3] - 0.3) * 2
        positions = np.column_stack((3 * times, np.zeros(len(times)), z))
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "flights.h5"
            with h5py.File(path, "w") as handle:
                for key in ("0", "1"):
                    group = handle.create_group(f"originals/{key}")
                    group["launch_param"] = [0.3, 0.2, 1200., 1200., 1200.]
                    group["time_stamps"], group["positions"] = times, positions
            flights, manifest = load_aimy(path)
        self.assertEqual(len(flights), 2)
        self.assertEqual(flights[0].split, flights[1].split)
        self.assertLess(flights[0].times[-1] + times[5], 0.3)
        self.assertEqual(len(manifest["input_sha256"]), 1)


if __name__ == "__main__":
    unittest.main()
