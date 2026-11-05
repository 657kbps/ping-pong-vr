#!/usr/bin/env python3
"""Checks role isolation, coordinate transforms and missing-sample treatment."""
import copy
import importlib.util
import math
from pathlib import Path
import unittest

ROOT = Path(__file__).resolve().parents[1]
SPEC = importlib.util.spec_from_file_location("motion_analysis", ROOT / "tools/analyze_pico_motion.py")
ANALYSIS = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(ANALYSIS)


def frame(number=10):
    motions, tracking = [], []
    for key, role, speed in ((1, "human", 1.), (2, "ai", 10.)):
        origin = [0, 1, 0]
        q = [0, 0, 0, 1]
        motions.append({"id": key, "origin": origin, "end_origin": origin, "rotation": q,
                        "end_rotation": q, "velocity": [speed, 0, 0], "angular_velocity": [0, 0, 0],
                        "center_of_mass": origin})
        tracking.append({"id": key, "controlled_by": role, "physics_pose": {"origin": origin, "rotation_xyzw": q},
                         "target_pose": {"origin": list(origin), "rotation_xyzw": q}})
    return {"physics_frame": number, "dt_s": 1/180, "tracking": tracking, "paddle_motions": motions,
            "kernel_result": {"events": []}}


class MotionTests(unittest.TestCase):
    def test_sign_equivalent_quaternions(self):
        self.assertAlmostEqual(ANALYSIS.rotation_angle([0, 0, 0, 1], [0, 0, 0, -1]), 0)
        self.assertAlmostEqual(ANALYSIS.rotation_angle([0, 0, 0, 1], [0, 1, 0, 0]), math.pi)

    def test_opponent_rotation_preserves_up_and_handedness(self):
        self.assertEqual(ANALYSIS.facing_player([2, 3, 4], "ai"), [-2, 3, -4])
        self.assertEqual(ANALYSIS.facing_player([2, 3, 4], "human"), [2, 3, 4])
        x = ANALYSIS.facing_player([1, 0, 0], "ai")
        z = ANALYSIS.facing_player([0, 0, 1], "ai")
        self.assertEqual(ANALYSIS._MATH.cross(x, [0, 1, 0]), tuple(z))

    def test_roles_do_not_share_statistics(self):
        analysis = ANALYSIS.MotionAnalysis()
        analysis.consume(frame(), 1)
        roles = analysis.result()["roles"]
        self.assertEqual(roles["human"]["snapshots"]["blade_speed_m_s"]["max"], 1.)
        self.assertEqual(roles["ai"]["snapshots"]["blade_speed_m_s"]["max"], 10.)

    def test_capture_gap_is_not_a_teleport(self):
        analysis = ANALYSIS.MotionAnalysis()
        analysis.consume(frame(), 1)
        later = frame(100)
        later["tracking"][0]["target_pose"]["origin"][0] = 10
        analysis.consume(later, 2)
        self.assertNotIn("target_step_m", analysis.samples["human"])
        adjacent = copy.deepcopy(later)
        adjacent["physics_frame"] += 1
        analysis.consume(adjacent, 2.01)
        self.assertEqual(analysis.result()["roles"]["human"]["snapshots"]["target_step_m"]["n"], 1)

    def test_disabled_paddle_is_excluded(self):
        data = frame()
        data["tracking"][1]["collision_enabled"] = False
        analysis = ANALYSIS.MotionAnalysis()
        analysis.consume(data, 1)
        self.assertEqual(list(analysis.result()["roles"]), ["human"])

    def test_front_and_back_are_actual_rubber_normals(self):
        data = frame()
        data["kernel_result"]["events"] = [
            {"kind": "paddle", "paddle_id": 1, "normal": [0, 0, -1], "rubber": True, "paddle_velocity": [1, 0, 0]},
            {"kind": "paddle", "paddle_id": 2, "normal": [0, 0, 1], "rubber": True, "paddle_velocity": [10, 0, 0]},
            {"kind": "paddle", "paddle_id": 2, "normal": [0, 1, 0], "rubber": False, "paddle_velocity": [10, 0, 0]}]
        analysis = ANALYSIS.MotionAnalysis()
        analysis.consume(data, 1)
        roles = analysis.result()["roles"]
        self.assertEqual(roles["human"]["rubber_faces"], {"back": 1})
        self.assertEqual(roles["ai"]["rubber_faces"], {"front": 1})

    def test_percentile_interpolation_and_empty_samples(self):
        self.assertIsNone(ANALYSIS.percentile([], .99))
        self.assertEqual(ANALYSIS.percentile([10, 0], .95), 9.5)
        self.assertEqual(ANALYSIS.distribution([])["n"], 0)


if __name__ == "__main__":
    unittest.main()
