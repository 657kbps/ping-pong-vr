#!/usr/bin/env python3
"""Synthetic independent geometry and policy classification checks; no device data."""
import copy
import importlib.util
import json
import math
from pathlib import Path
import unittest

ROOT = Path(__file__).resolve().parents[1]
SPEC = importlib.util.spec_from_file_location('collision_analysis', ROOT / 'tools/analyze_pico_collisions.py')
ANALYSIS = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(ANALYSIS)


def fixture():
    profile = json.loads((ROOT / 'physics_profiles/baseline-v1.json').read_text())
    profile['drag_speed_values'] = [0.0] * len(profile['drag_speed_values'])
    profile['magnus_coeff'] = 0.0
    motion = {'id': 7, 'origin': [0, 2, 0], 'end_origin': [0, 2, 0], 'rotation': [0, 0, 0, 1],
              'end_rotation': [0, 0, 0, 1], 'center_of_mass': [0, 2.165, 0], 'velocity': [0, 0, 0],
              'angular_velocity': [0, 0, 0], 'front': profile['rubber_presets']['balanced'],
              'back': profile['rubber_presets']['balanced']}
    pose = {'origin': motion['origin'], 'rotation_xyzw': motion['rotation']}
    data = {'sample_us': 2000, 'physics_frame': 100, 'ball_id': 2, 'launch_id': 1, 'backend': 'native',
            'profile_id': profile['profile_id'], 'dt_s': 0.02, 'gravity_scale': 0,
            'ball_before': {'position': [0, 2.165, 0.04], 'velocity': [0, 0, -2], 'spin': [0, 0, 0]},
            'paddle_motions': [motion], 'tracking': [{'id': 7, 'controlled_by': 'human',
                'physics_pose': copy.deepcopy(pose), 'visual_pose': copy.deepcopy(pose), 'target_sample_us': 1000}],
            'kernel_result': {'valid': True, 'position': [0, 2.165, 0], 'velocity': [0, 0, -2], 'spin': [0, 0, 0],
                'events': [], 'net_events': [], 'collision_diagnostics': [{'paddle_id': 7, 'sweeps': 20,
                'blade_candidates': 0, 'handle_candidates': 0}], 'kernel_time_start': 0.0}}
    return profile, data


def analyze(profile, data):
    return ANALYSIS.analyze([
        ('SYNTHETIC', 1, {'event': 'collision_profile', 'data': {'profile_json': json.dumps(profile)}}),
        ('SYNTHETIC', 2, {'event': 'collision_tick', 'data': data})])


class CollisionAnalysisTest(unittest.TestCase):
    def test_cylinder_surface_and_rim(self):
        distance, _, normal = ANALYSIS.cylinder((0, 0, 0.03))
        self.assertAlmostEqual(distance, 0.024)
        self.assertEqual(normal, (0, 0, 1))
        self.assertAlmostEqual(ANALYSIS.cylinder((0.1, 0, 0))[0], 0.021)
        self.assertAlmostEqual(ANALYSIS.box((0, 0, 0))[0], -0.009)

    def test_high_resolution_witness_identifies_clear_ccd_miss_candidate(self):
        profile, data = fixture()
        result = analyze(profile, data)
        self.assertEqual(result['counts']['ccd_miss_candidate'], 1)
        incident = result['incidents'][0]
        self.assertAlmostEqual(incident['geometry']['entry']['time_s'], 0.007, places=6)
        self.assertLess(incident['geometry']['blade_distance_m'], 0)

    def test_cooldown_policy_is_separate_from_ccd(self):
        profile, data = fixture()
        data['kernel_result']['collision_diagnostics'][0] = {'paddle_id': 7, 'sweeps': 0, 'cooldown_skip_substeps': 20}
        result = analyze(profile, data)
        self.assertEqual(result['counts']['cooldown_suppressed_intersection'], 1)
        self.assertNotIn('ccd_miss_candidate', result['counts'])

    def test_episode_policy_is_separate_from_ccd(self):
        profile, data = fixture()
        data['kernel_result']['collision_diagnostics'][0] = {'paddle_id': 7, 'sweeps': 0, 'episode_skip_substeps': 20}
        self.assertEqual(analyze(profile, data)['counts']['episode_suppressed_intersection'], 1)

    def test_missing_diagnostics_does_not_assert_ccd_bug(self):
        profile, data = fixture()
        del data['kernel_result']['collision_diagnostics']
        result = analyze(profile, data)
        self.assertEqual(result['counts']['missing_kernel_diagnostics_ticks'], 1)
        self.assertEqual(result['counts']['geometric_intersection_needs_replay'], 1)

    def test_replay_disagreement_does_not_assert_ccd_bug(self):
        profile, data = fixture()
        data['kernel_result']['position'][0] += 0.01
        result = analyze(profile, data)
        self.assertEqual(result['counts']['free_flight_replay_mismatch'], 1)
        self.assertNotIn('ccd_miss_candidate', result['counts'])

    def test_snapshot_visual_overlap_and_pose_gap(self):
        profile, data = fixture()
        for key in ('origin', 'end_origin', 'center_of_mass'):
            data['paddle_motions'][0][key][0] = 0.3
        data['tracking'][0]['physics_pose']['origin'][0] = 0.3
        result = analyze(profile, data)
        self.assertEqual(result['counts']['visual_snapshot_overlap_only'], 1)
        self.assertAlmostEqual(result['metrics']['visual_physics_blade_gap_mm']['max'], 300)
        self.assertAlmostEqual(result['metrics']['target_age_ms']['max'], 1)

    def test_tangent_is_uncertain(self):
        profile, data = fixture()
        data['ball_before']['position'][0] = 0.099
        data['kernel_result']['position'][0] = 0.099
        result = analyze(profile, data)
        self.assertEqual(result['counts']['grazing_or_separating_overlap'], 1)
        self.assertNotIn('ccd_miss_candidate', result['counts'])

    def test_disabled_physical_geometry_is_reported_without_ccd_accusation(self):
        profile, data = fixture()
        data['tracking'][0]['collision_enabled'] = False
        data['ball_before']['position'][2] = 0.02
        data['paddle_motions'] = []
        result = analyze(profile, data)
        self.assertEqual(result['counts']['disabled_human_paddle_ticks'], 1)
        self.assertEqual(result['counts']['disabled_paddle_snapshot_overlap'], 1)
        self.assertNotIn('ccd_miss_candidate', result['counts'])

    def test_measured_linear_restitution_and_normal_spin_damping(self):
        profile, data = fixture()
        for side in ('front', 'back'):
            data['paddle_motions'][0][side].update(restitution_at_rest=0.9,
                restitution_slope_per_m_s=-0.02, spin_damping=0.5)
        event = {'normal': [0, 0, 1], 'incoming_velocity': [0, 0, -2],
                 'incoming_spin': [0, 0, 20], 'paddle_velocity': [0, 0, 0]}
        velocity, spin = ANALYSIS.rubber_response(event, data['paddle_motions'][0], profile, 0.5)
        self.assertAlmostEqual(velocity[2], 1.72)
        self.assertAlmostEqual(spin[2], 10.0)

    def test_normal_rubber_direction_and_restitution(self):
        profile, data = fixture()
        rubber = profile['rubber_presets']['balanced']
        restitution = rubber['restitution_at_speed'] + (rubber['restitution_at_rest']-rubber['restitution_at_speed'])*math.exp(-2/profile['rubber_speed_decay'])
        event = {'kind': 'paddle', 'paddle_id': 7, 'position': [0, 2.165, 0.006], 'time': 0.007,
            'normal': [0, 0, 1], 'incoming_velocity': [0, 0, -2], 'incoming_spin': [0, 0, 0],
            'paddle_velocity': [0, 0, 0], 'velocity': [0, 0, 2*restitution], 'spin': [0, 0, 0], 'rubber': True}
        data['kernel_result']['events'] = [event]
        result = analyze(profile, data)
        self.assertEqual(result['counts']['paddle_contacts'], 1)
        self.assertLess(result['metrics']['rubber_velocity_residual_m_s']['max'], 1e-12)
        self.assertEqual(result['metrics']['rubber_direction_residual_deg']['max'], 0.0)
        self.assertNotIn('ccd_miss_candidate', result['counts'])

    def test_contact_velocity_uses_moving_com(self):
        _, data = fixture()
        motion = data['paddle_motions'][0]
        motion['end_origin'] = [0.1, 2, 0]
        motion['end_rotation'] = [0, math.sin(0.125), 0, math.cos(0.125)]
        motion['velocity'] = [10, 0, 0]
        motion['angular_velocity'] = [0, 25, 0]
        result = ANALYSIS.point_velocity(motion, [0.06, 2.165, 0.006], 0.6)
        self.assertAlmostEqual(result[0], 10.15)
        self.assertAlmostEqual(result[2], 0.0)

    def test_high_speed_crossing_cannot_hide_between_samples(self):
        profile, data = fixture()
        data['dt_s'] = 1/180
        data['ball_before']['position'][2] = 0.12
        data['ball_before']['velocity'][2] = -42
        data['kernel_result']['position'] = list(ANALYSIS.free_flight(data, profile)[-1][1])
        self.assertEqual(analyze(profile, data)['counts']['ccd_miss_candidate'], 1)

    def test_prior_net_impulse_excludes_unavailable_cloth_replay(self):
        profile, data = fixture()
        data['kernel_result']['events'] = [{'kind': 'net'}]
        result = analyze(profile, data)
        self.assertEqual(result['counts']['ticks_with_contacts'], 1)
        self.assertNotIn('ccd_miss_candidate', result['counts'])


if __name__ == '__main__':
    unittest.main()
