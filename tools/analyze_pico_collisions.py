#!/usr/bin/env python3
"""Analyze opt-in native collision JSONL. All geometry is independent stdlib code.

A deep overlap in a contact-free tick is evidence from recorded simulation inputs,
not proof that a physical controller or a human's intended racket pose was correct.
Visual comparisons use captured pose snapshots, not a reconstructed display timeline.
"""
from __future__ import annotations

import argparse
from bisect import bisect_left
from collections import Counter, defaultdict
import json
import math
from pathlib import Path
from typing import Any

RADIUS = 0.02
BLADE_RADIUS = 0.079
BLADE_OFFSET = 0.165
HALF_DEPTH = 0.006
MASS = 0.0027
INERTIA = 2.0 / 3.0 * MASS * RADIUS**2
STEP = 0.001
GEOMETRY_STEP = 0.0005
DEEP_OVERLAP = 0.001


def add(a, b): return tuple(x + y for x, y in zip(a, b))
def sub(a, b): return tuple(x - y for x, y in zip(a, b))
def scale(a, s): return tuple(x * s for x in a)
def dot(a, b): return sum(x * y for x, y in zip(a, b))
def length(a): return math.sqrt(dot(a, a))
def cross(a, b): return (a[1]*b[2]-a[2]*b[1], a[2]*b[0]-a[0]*b[2], a[0]*b[1]-a[1]*b[0])
def lerp(a, b, t): return add(a, scale(sub(b, a), t))
def unit(a): return scale(a, 1.0 / max(length(a), 1e-30))
def capped(a, maximum): return scale(a, min(1.0, maximum / max(length(a), 1e-30)))
def conjugate(q): return (-q[0], -q[1], -q[2], q[3])
def rotate(q, v): return add(v, scale(cross(q[:3], add(cross(q[:3], v), scale(v, q[3]))), 2.0))


def slerp(a, b, t):
    cosine = dot(a, b)
    if cosine < 0:
        b, cosine = scale(b, -1), -cosine
    if cosine > 0.9995:
        return unit(lerp(a, b, t))
    angle = math.acos(max(-1.0, min(1.0, cosine)))
    return add(scale(a, math.sin((1-t)*angle)/math.sin(angle)), scale(b, math.sin(t*angle)/math.sin(angle)))


def angle_degrees(a, b):
    if min(length(a), length(b)) < 1e-8:
        return None
    return math.degrees(math.acos(max(-1.0, min(1.0, dot(unit(a), unit(b))))))


def curve(points, values, value):
    if value <= points[0]: return values[0]
    index = bisect_left(points, value)
    if index == len(points): return values[-1]
    t = (value-points[index-1]) / max(points[index]-points[index-1], 1e-6)
    return values[index-1] + (values[index]-values[index-1])*t


def free_flight(data, profile):
    """Same 1ms flight law, independently implemented; validates its final state."""
    dt = data['dt_s']
    if not 0 < dt <= 0.1:
        raise ValueError('invalid coarse physics dt')
    state = data['ball_before']
    position, velocity, spin = tuple(state['position']), tuple(state['velocity']), tuple(state['spin'])
    samples = [(0.0, position, velocity, spin)]
    elapsed = 0.0
    while elapsed < dt - 1e-7:
        h = min(STEP, dt-elapsed)
        speed = length(velocity)
        acceleration = (0.0, -9.80665*data['gravity_scale'], 0.0)
        if speed > 0.0001:
            drag = curve(profile['drag_speed_points'], profile['drag_speed_values'], speed)
            ratio = length(spin)*RADIUS/speed
            magnus = profile['magnus_coeff'] * curve(profile['magnus_speed_points'], profile['magnus_speed_values'], speed)
            magnus *= min(1.0, max(profile['magnus_saturation_floor'], profile['magnus_spin_ratio_knee']/max(ratio, 0.0001)))
            acceleration = add(acceleration, add(scale(velocity, -drag*speed), scale(cross(spin, velocity), magnus)))
        velocity = capped(add(velocity, scale(acceleration, h)), 42.0)
        spin = scale(spin, math.exp(-profile['spin_decay']*h))
        position = add(position, scale(velocity, h))
        elapsed += h
        samples.append((elapsed, position, velocity, spin))
    return samples


def cylinder(point):
    radial = math.hypot(point[0], point[1])
    direction = (point[0]/radial, point[1]/radial, 0.0) if radial > 1e-7 else (1.0, 0.0, 0.0)
    nearest = add(scale(direction, min(radial, BLADE_RADIUS)), (0, 0, max(-HALF_DEPTH, min(HALF_DEPTH, point[2]))))
    delta = sub(point, nearest)
    distance = length(delta)
    if distance > 1e-7: return distance, nearest, scale(delta, 1/distance)
    edge, face = BLADE_RADIUS-radial, HALF_DEPTH-abs(point[2])
    normal = (0, 0, 1 if point[2] >= 0 else -1) if face <= edge else direction
    depth = min(face, edge)
    return -depth, add(point, scale(normal, depth)), normal


def box(point):
    half = (0.0155, 0.04, 0.009)
    nearest = tuple(max(-h, min(h, x)) for x, h in zip(point, half))
    delta = sub(point, nearest)
    distance = length(delta)
    if distance > 1e-7: return distance, nearest, scale(delta, 1/distance)
    gaps = [h-abs(x) for x, h in zip(point, half)]
    axis = min(range(3), key=lambda i: gaps[i])
    normal = tuple((1 if point[i] >= 0 else -1) if i == axis else 0 for i in range(3))
    return -gaps[axis], add(point, scale(normal, gaps[axis])), normal


def pose_at(motion, fraction):
    return lerp(motion['origin'], motion['end_origin'], fraction), slerp(motion['rotation'], motion['end_rotation'], fraction)


def point_velocity(motion, point, fraction):
    origin, rotation = pose_at(motion, fraction)
    local_com = rotate(conjugate(motion['rotation']), sub(motion['center_of_mass'], motion['origin']))
    com = add(origin, rotate(rotation, local_com))
    return add(motion['velocity'], cross(motion['angular_velocity'], sub(point, com)))


def surface(position, motion, fraction, handle=False):
    origin, rotation = pose_at(motion, fraction)
    offset = (0, 0.04 if handle else BLADE_OFFSET, 0)
    local = sub(rotate(conjugate(rotation), sub(position, origin)), offset)
    distance, point, normal = box(local) if handle else cylinder(local)
    return distance, add(origin, rotate(rotation, add(point, offset))), rotate(rotation, normal)


def probe(samples, motion, dt):
    """At most 0.5mm relative surface travel/sample, then bisect first entry.

    A >1mm measured penetration is a robust intersection witness. Near tangencies
    are labelled uncertain rather than promoted to confirmed tunneling.
    """
    angle = 2*math.acos(min(1.0, abs(dot(motion['rotation'], motion['end_rotation']))))
    motion_travel = length(sub(motion['end_origin'], motion['origin'])) + 0.26*angle
    minima = [math.inf, math.inf]
    first_entry = None
    for before, after in zip(samples, samples[1:]):
        t0, pos0 = before[:2]
        t1, pos1, velocity = after[:3]
        count = max(1, math.ceil((length(sub(pos1, pos0))+motion_travel*(t1-t0)/dt)/GEOMETRY_STEP))
        if count > 10000:
            raise ValueError('unbounded recorded paddle motion')
        for handle in (False, True):
            previous_d = None
            previous_time = t0
            for index in range(count+1):
                local = index/count
                time = t0 + (t1-t0)*local
                position = lerp(pos0, pos1, local)
                distance, point, normal = surface(position, motion, time/dt, handle)
                minima[int(handle)] = min(minima[int(handle)], distance)
                if first_entry is None and distance <= RADIUS and (previous_d is None or previous_d > RADIUS):
                    low, high = previous_time, time
                    for _ in range(24):
                        middle = (low+high)/2
                        middle_pos = lerp(pos0, pos1, (middle-t0)/(t1-t0))
                        if surface(middle_pos, motion, middle/dt, handle)[0] > RADIUS:
                            low = middle
                        else:
                            high = middle
                    entry_time = high
                    entry_pos = lerp(pos0, pos1, (entry_time-t0)/(t1-t0))
                    _, point, normal = surface(entry_pos, motion, entry_time/dt, handle)
                    approach = -dot(sub(velocity, point_velocity(motion, point, entry_time/dt)), normal)
                    if approach > 0.05:
                        first_entry = {'time_s': entry_time, 'approach_m_s': approach, 'handle': handle}
                previous_d, previous_time = distance, time
    return {'blade_distance_m': minima[0], 'handle_distance_m': minima[1], 'entry': first_entry}


def rubber_response(event, motion, profile, fraction):
    normal, velocity, spin = event['normal'], event['incoming_velocity'], event['incoming_spin']
    paddle_velocity = event['paddle_velocity']
    _, rotation = pose_at(motion, fraction)
    rubber = motion['front'] if dot(normal, rotate(rotation, (0, 0, 1))) >= 0 else motion['back']
    relative = sub(add(velocity, cross(spin, scale(normal, -RADIUS))), paddle_velocity)
    signed = dot(relative, normal)
    if signed >= -0.02: return tuple(velocity), tuple(spin)
    normal_speed = -signed
    slope = rubber.get('restitution_slope_per_m_s')
    restitution = max(0.40, min(0.95, rubber['restitution_at_rest'] + slope*normal_speed)) if slope is not None else rubber['restitution_at_speed'] + (rubber['restitution_at_rest']-rubber['restitution_at_speed'])*math.exp(-normal_speed/profile['rubber_speed_decay'])
    tangent = sub(relative, scale(normal, signed))
    delta = capped(scale(tangent, -(1+rubber['lateral_restitution'])), 2.5*rubber['friction']*(1+restitution)*normal_speed)
    outgoing = add(add(velocity, scale(normal, (1+restitution)*normal_speed)), scale(delta, 1/2.5))
    out_spin = sub(spin, scale(cross(normal, delta), 0.6/RADIUS))
    damping = rubber.get('spin_damping')
    if damping is not None:
        out_spin = add(out_spin, scale(normal, dot(out_spin, normal)*(damping-1)))
    if rubber['throw_coefficient'] > 1:
        outgoing = add(outgoing, scale(normal, (rubber['throw_coefficient']-1)*length(delta)))
    def energy(v, w): return 0.5*MASS*dot(sub(v, paddle_velocity), sub(v, paddle_velocity)) + 0.5*INERTIA*dot(w, w)
    before, after = energy(velocity, spin), energy(outgoing, out_spin)
    if after > before and after > 1e-7:
        factor = math.sqrt(before/after)
        outgoing, out_spin = lerp(velocity, outgoing, factor), lerp(spin, out_spin, factor)
    return capped(outgoing, 42.0), capped(out_spin, 900.0)


def distribution(values):
    if not values: return {'count': 0}
    values = sorted(values)
    def percentile(f): return values[max(0, math.ceil(f*len(values))-1)]
    return {'count': len(values), 'p50': percentile(0.5), 'p95': percentile(0.95), 'p99': percentile(0.99), 'max': values[-1]}


def static_motion(pose):
    return {'origin': pose['origin'], 'end_origin': pose['origin'], 'rotation': pose['rotation_xyzw'],
            'end_rotation': pose['rotation_xyzw'], 'velocity': (0, 0, 0), 'angular_velocity': (0, 0, 0),
            'center_of_mass': pose['origin']}


def analyze(records, include_ai=False):
    profiles = {}
    counts = Counter()
    metrics = defaultdict(list)
    incidents = []
    for source, line, record in records:
        data = record.get('data', {})
        if record.get('event') == 'session':
            profiles.clear()
            continue
        if record.get('event') == 'collision_profile':
            profile = json.loads(data['profile_json'])
            profiles[profile['profile_id']] = profile
            continue
        if record.get('event') != 'collision_tick': continue
        counts['ticks'] += 1
        if data.get('backend') != 'native':
            counts['unsupported_backend_ticks'] += 1
            continue
        profile = profiles.get(data['profile_id'])
        if profile is None:
            counts['missing_profile_ticks'] += 1
            continue
        result = data['kernel_result']
        if not result.get('valid', False):
            counts['invalid_kernel_ticks'] += 1
            continue
        tracking = {item['id']: item for item in data['tracking']}
        diagnostics = {item['paddle_id']: item for item in result.get('collision_diagnostics', [])}
        if 'collision_diagnostics' not in result: counts['missing_kernel_diagnostics_ticks'] += 1
        events = result.get('events', [])
        counts['ticks_with_contacts'] += bool(events)
        samples = free_flight(data, profile) if not events else None
        free_error = length(sub(samples[-1][1], result['position'])) if samples else None
        if free_error is not None: metrics['free_flight_end_error_mm'].append(free_error*1000)
        for pad in tracking.values():
            role = pad.get('controlled_by')
            if role != 'human' and not include_ai: continue
            if pad.get('collision_enabled', True): continue
            counts['disabled_human_paddle_ticks' if role == 'human' else 'disabled_ai_paddle_ticks'] += 1
            pose = pad.get('physics_pose')
            if not pose: continue
            motion = static_motion(pose)
            position = data['ball_before']['position']
            # An instantaneous physical overlap proves disabled geometry was
            # intangible; it does not reconstruct unrecorded disabled motion.
            depth = RADIUS - min(surface(position, motion, 0, handle)[0] for handle in (False, True))
            if depth > DEEP_OVERLAP:
                counts['disabled_paddle_snapshot_overlap'] += 1
                incidents.append({'source': source, 'line': line, 'physics_frame': data['physics_frame'],
                    'paddle_id': pad['id'], 'controlled_by': role,
                    'classification': 'disabled_paddle_snapshot_overlap', 'depth_mm': depth*1000})
        for raw_motion in data['paddle_motions']:
            motion = dict(raw_motion)
            motion['rotation'], motion['end_rotation'] = unit(motion['rotation']), unit(motion['end_rotation'])
            pad = tracking.get(motion['id'], {})
            if not include_ai and pad.get('controlled_by') != 'human': continue
            counts['human_paddle_ticks' if pad.get('controlled_by') == 'human' else 'ai_paddle_ticks'] += 1
            stats = diagnostics.get(motion['id'], {})
            counts['paddle_ticks_with_cooldown_skip'] += bool(stats.get('cooldown_skip_substeps', 0))
            counts['paddle_ticks_with_episode_skip'] += bool(stats.get('episode_skip_substeps', 0))
            counts['separating_candidates'] += stats.get('separating_candidates', 0)
            for field, metric in (('commanded_com_velocity', 'native_commanded_com_velocity_gap_m_s'),
                                  ('engine_com_velocity', 'native_engine_com_velocity_gap_m_s')):
                if field in pad:
                    metrics[metric].append(length(sub(motion['velocity'], pad[field])))
            physical, visual = pad.get('physics_pose'), pad.get('visual_pose')
            if physical and visual:
                blade = (0, BLADE_OFFSET, 0)
                physical_center = add(physical['origin'], rotate(physical['rotation_xyzw'], blade))
                visual_center = add(visual['origin'], rotate(visual['rotation_xyzw'], blade))
                metrics['visual_physics_blade_gap_mm'].append(length(sub(visual_center, physical_center))*1000)
                metrics['visual_physics_angle_deg'].append(math.degrees(2*math.acos(min(1.0, abs(dot(physical['rotation_xyzw'], visual['rotation_xyzw']))))))
            target = pad.get('target_pose')
            if physical and target:
                blade = (0, BLADE_OFFSET, 0)
                physical_center = add(physical['origin'], rotate(physical['rotation_xyzw'], blade))
                target_center = add(target['origin'], rotate(target['rotation_xyzw'], blade))
                metrics['target_physics_blade_gap_mm'].append(length(sub(target_center, physical_center))*1000)
            for key in ('target', 'visual', 'solver'):
                stamp = pad.get(key+'_sample_us', 0)
                if stamp: metrics[key+'_age_ms'].append((data.get('sample_us', record.get('monotonic_us', 0))-stamp)/1000)
            for event in events:
                if event.get('kind') != 'paddle' or event.get('paddle_id') != motion['id']: continue
                counts['paddle_contacts'] += 1
                fraction = (event['time']-result.get('kernel_time_start', event['time']))/data['dt_s']
                if not 0 <= fraction <= 1+1e-6:
                    counts['invalid_contact_time'] += 1
                    continue
                expected_point_v = point_velocity(motion, event['position'], fraction)
                point_error = length(sub(expected_point_v, event['paddle_velocity']))
                metrics['contact_point_velocity_error_m_s'].append(point_error)
                if point_error > 0.001 and len(incidents) < 100:
                    incidents.append({'source': source, 'line': line, 'physics_frame': data['physics_frame'],
                        'paddle_id': motion['id'], 'classification': 'contact_point_velocity_mismatch',
                        'expected_velocity': expected_point_v, 'recorded_velocity': event['paddle_velocity'], 'error_m_s': point_error})
                if event.get('rubber'):
                    expected, expected_spin = rubber_response(event, motion, profile, fraction)
                    velocity_residual = length(sub(expected, event['velocity']))
                    metrics['rubber_velocity_residual_m_s'].append(velocity_residual)
                    if velocity_residual > 0.001 and len(incidents) < 100:
                        incidents.append({'source': source, 'line': line, 'physics_frame': data['physics_frame'],
                            'paddle_id': motion['id'], 'classification': 'rubber_law_mismatch', 'residual_m_s': velocity_residual,
                            'expected_velocity': expected, 'recorded_velocity': event['velocity']})
                    metrics['rubber_spin_residual_rad_s'].append(length(sub(expected_spin, event['spin'])))
                    angle = angle_degrees(expected, event['velocity'])
                    if angle is not None: metrics['rubber_direction_residual_deg'].append(angle)
            if events: continue  # A prior impulse changes the free path; do not invent a replay.
            if free_error is None or free_error > 0.0001:
                counts['free_flight_replay_mismatch'] += 1
                continue
            geometry = probe(samples, motion, data['dt_s'])
            minimum = min(geometry['blade_distance_m'], geometry['handle_distance_m'])
            classification = 'no_geometric_intersection'
            if minimum < RADIUS-DEEP_OVERLAP and geometry['entry']:
                if stats.get('cooldown_skip_substeps', 0) and not stats.get('sweeps', 0):
                    classification = 'cooldown_suppressed_intersection'
                elif stats.get('episode_skip_substeps', 0) and not stats.get('sweeps', 0):
                    classification = 'episode_suppressed_intersection'
                elif stats.get('sweeps', 0) and not stats.get('blade_candidates', 0) and not stats.get('handle_candidates', 0):
                    classification = 'ccd_miss_candidate'
                elif stats.get('separating_candidates', 0):
                    classification = 'approach_filter_miss_candidate'
                else:
                    classification = 'geometric_intersection_needs_replay'
            elif minimum <= RADIUS+DEEP_OVERLAP:
                classification = 'grazing_or_separating_overlap'
            elif visual:
                visual_geometry = probe(samples, static_motion(visual), data['dt_s'])
                if min(visual_geometry[key] for key in ('blade_distance_m', 'handle_distance_m')) < RADIUS-DEEP_OVERLAP:
                    classification = 'visual_snapshot_overlap_only'
            counts[classification] += 1
            if classification not in ('no_geometric_intersection', 'grazing_or_separating_overlap') and len(incidents) < 100:
                incidents.append({'source': source, 'line': line, 'physics_frame': data['physics_frame'], 'ball_id': data['ball_id'],
                    'paddle_id': motion['id'], 'classification': classification, 'geometry': geometry, 'diagnostics': stats})
    return {'schema_version': 1, 'counts': dict(counts), 'metrics': {name: distribution(values) for name, values in sorted(metrics.items())},
            'incidents': incidents, 'limits': [
                'Recorded simulation inputs are not physical tracking ground truth.',
                'Miss checks require a contact-free tick and free-flight replay within 0.1mm; cloth/rigid impulse ticks are excluded.',
                'Geometry samples move at most 0.5mm relative to the surface; only >1mm overlap with >0.05m/s approach is a deep-intersection candidate.',
                'Visual-only overlap uses captured static pose snapshots, not a reconstructed display timeline.',
                'Cooldown and episode suppression report the existing policy, not automatically a gameplay bug.',
                'Direction residual tests model consistency, not agreement with a player\'s intended racket orientation.']}


def read_records(paths):
    for path in paths:
        with path.open(encoding='utf-8') as stream:
            for line, text in enumerate(stream, 1):
                if text.strip():
                    try:
                        record = json.loads(text, parse_constant=lambda value: (_ for _ in ()).throw(ValueError('nonfinite JSON: '+value)))
                    except (ValueError, json.JSONDecodeError) as error:
                        raise ValueError(f'{path}:{line}: {error}') from error
                    yield str(path), line, record


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('inputs', type=Path, nargs='+')
    parser.add_argument('--output', type=Path)
    parser.add_argument('--include-ai', action='store_true')
    args = parser.parse_args()
    if args.output and args.output.resolve() in {path.resolve() for path in args.inputs}:
        parser.error('output must not overwrite a capture input')
    try:
        result = analyze(read_records(args.inputs), args.include_ai)
    except (ValueError, KeyError, TypeError, OSError) as error:
        parser.exit(2, f'capture analysis failed: {error}\n')
    text = json.dumps(result, indent=2, allow_nan=False)+'\n'
    if args.output:
        args.output.parent.mkdir(parents=True, exist_ok=True)
        args.output.write_text(text, encoding='utf-8')
    else:
        print(text, end='')
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
