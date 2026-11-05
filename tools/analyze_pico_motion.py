#!/usr/bin/env python3
"""Compare captured human/AI paddle motion. No claims about tracking ground truth.

Physics snapshots are proximity-gated, and commanded derivatives are sampled at
180 Hz. Impact metrics are event-weighted; snapshot metrics are tick-weighted.
"""
import argparse
from collections import Counter, defaultdict
import importlib.util
import json
import math
from pathlib import Path

_SPEC = importlib.util.spec_from_file_location("collision_math", Path(__file__).with_name("analyze_pico_collisions.py"))
_MATH = importlib.util.module_from_spec(_SPEC)
_SPEC.loader.exec_module(_MATH)


def percentile(values, fraction):
    if not values:
        return None
    ordered = sorted(values)
    position = fraction * (len(ordered) - 1)
    lo = int(position)
    hi = min(lo + 1, len(ordered) - 1)
    return ordered[lo] + (ordered[hi] - ordered[lo]) * (position - lo)


def distribution(values):
    return {"n": len(values), "p50": percentile(values, .5), "p95": percentile(values, .95),
            "p99": percentile(values, .99), "max": max(values) if values else None}


def rotation_angle(a, b):
    return 2 * math.acos(min(1.0, abs(_MATH.dot(_MATH.unit(a), _MATH.unit(b)))))


def facing_player(vector, role):
    """Rotate AI world coordinates 180 degrees about Y; never reflect Y."""
    return [-vector[0], vector[1], -vector[2]] if role == "ai" else list(vector)


class MotionAnalysis:
    def __init__(self):
        self.samples = defaultdict(lambda: defaultdict(list))
        self.contacts = defaultdict(list)
        self.faces = defaultdict(Counter)
        self.previous = {}
        self.max_steps = defaultdict(list)
        self.ticks = 0

    def consume(self, data, time):
        self.ticks += 1
        tracking = {p["id"]: p for p in data.get("tracking", [])}
        motions = {p["id"]: p for p in data.get("paddle_motions", [])}
        for key, pose in tracking.items():
            role = pose["controlled_by"]
            if role not in ("human", "ai") or not pose.get("collision_enabled", True):
                continue
            motion = motions.get(key)
            if motion is None:
                continue
            samples = self.samples[role]
            q = _MATH.unit(motion["rotation"])
            blade = _MATH.add(motion["origin"], _MATH.rotate(q, (0, .165, 0)))
            omega = motion["angular_velocity"]
            velocity = _MATH.point_velocity(motion, blade, 0)
            samples["blade_speed_m_s"].append(_MATH.length(velocity))
            samples["angular_speed_rad_s"].append(_MATH.length(omega))
            samples["blade_height_m"].append(blade[1])
            shaft = _MATH.rotate(q, (0, 1, 0))
            samples["shaft_from_vertical_deg"].append(math.degrees(math.acos(max(-1., min(1., shaft[1])))))
            target = pose.get("target_pose", pose["physics_pose"])
            target_q = _MATH.unit(target["rotation_xyzw"])
            center = _MATH.add(target["origin"], _MATH.rotate(target_q, (0, .165, 0)))
            frame = data["physics_frame"]
            previous = self.previous.get(key)
            if previous and frame == previous["frame"] + 1:
                dt = data["dt_s"]
                step = _MATH.length(_MATH.sub(center, previous["center"]))
                angle = rotation_angle(target_q, previous["q"])
                samples["target_step_m"].append(step)
                samples["target_turn_deg"].append(math.degrees(angle))
                samples["blade_acceleration_m_s2"].append(_MATH.length(_MATH.sub(velocity, previous["v"])) / dt)
                samples["angular_acceleration_rad_s2"].append(_MATH.length(_MATH.sub(omega, previous["w"])) / dt)
                if step > .08 or angle > .25:
                    self.max_steps[role].append({"time": time, "frame": frame, "step_m": step,
                                                 "turn_deg": math.degrees(angle), "center": center})
            self.previous[key] = {"frame": frame, "center": center, "q": target_q, "v": velocity, "w": omega}
        for event in data.get("kernel_result", {}).get("events", []):
            if event["kind"] != "paddle":
                continue
            key = event["paddle_id"]
            pose, motion = tracking.get(key), motions.get(key)
            if pose is None or motion is None:
                continue
            role = pose["controlled_by"]
            q = _MATH.unit(motion["rotation"])
            front = _MATH.rotate(q, (0, 0, 1))
            normal = event["normal"]
            if event["rubber"]:
                self.faces[role]["front" if _MATH.dot(front, normal) >= 0 else "back"] += 1
            record = {"time": time, "frame": data["physics_frame"], "rubber": event["rubber"],
                      "front_dot": _MATH.dot(front, normal),
                      "speed_m_s": _MATH.length(event["paddle_velocity"]),
                      "angular_speed_rad_s": _MATH.length(motion["angular_velocity"]),
                      "blade": facing_player(_MATH.add(motion["origin"], _MATH.rotate(q, (0, .165, 0))), role),
                      "grip": facing_player(motion["origin"], role),
                      "shaft": facing_player(_MATH.rotate(q, (0, 1, 0)), role),
                      "normal": facing_player(normal, role)}
            self.contacts[role].append(record)

    def result(self):
        return {"collision_ticks": self.ticks,
                "limitations": ["proximity-gated snapshots, not full-session motion", "world axes, no skeletal or human intent ground truth",
                                "180 Hz finite differences reflect XR update quantization; impact rates are more directly comparable"],
                "roles": {role: {"snapshots": {name: distribution(values) for name, values in fields.items()},
                                  "impact_speed_m_s": distribution([e["speed_m_s"] for e in self.contacts[role]]),
                                  "impact_angular_speed_rad_s": distribution([e["angular_speed_rad_s"] for e in self.contacts[role]]),
                                  "rubber_faces": dict(self.faces[role]), "contacts": self.contacts[role],
                                  "large_steps": sorted(self.max_steps[role], key=lambda e: e["step_m"], reverse=True)[:30]}
                          for role, fields in self.samples.items()}}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("capture", type=Path)
    parser.add_argument("--output", required=True, type=Path)
    args = parser.parse_args()
    analysis = MotionAnalysis()
    with args.capture.open() as source:
        for line in source:
            item = json.loads(line)
            if item["event"] == "collision_tick":
                analysis.consume(item["data"], item["monotonic_us"] / 1e6)
    report = analysis.result()
    args.output.write_text(json.dumps(report, ensure_ascii=False, indent=2) + "\n")
    for role, data in report["roles"].items():
        print(role, json.dumps({name: value for name, value in data.items() if name not in ("contacts", "large_steps")}, ensure_ascii=False))


if __name__ == "__main__":
    main()
