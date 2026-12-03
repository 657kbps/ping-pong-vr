#!/usr/bin/env python3
"""Cross-platform Godot regression runner for the Rust physics backend."""
import argparse
import os
from pathlib import Path
import re
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]
SUITES = {
    "menu_flow_test": ("tscn", "MENU FLOW TEST RESULT"),
    "runtime_test": ("tscn", "SMOKE TEST RESULT"),
    "physics_test": ("tscn", "PHYSICS TEST RESULT"),
    "hit_lab": ("tscn", "HIT LAB RESULT"),
    "ai_test": ("tscn", "AI TEST RESULT"),
    "ai_motion_test": ("tscn", "AI MOTION TEST RESULT"),
    "soft_net_test": ("tscn", "SOFT NET TEST RESULT"),
    "hall_environment_test": ("tscn", "HALL TEST RESULT"),
    "audio_test": ("tscn", "AUDIO TEST RESULT"),
    "haptic_test": ("tscn", "HAPTIC TEST RESULT"),
    "cycles_batching_test": ("gd", "CYCLES BATCH TEST"),
    "dynamic_lighting_test": ("gd", "DYNAMIC LIGHTING TEST"),
    "material_test": ("gd", "MATERIAL TEST RESULT"),
    "native_physics_test": ("gd", "NATIVE PHYSICS TEST RESULT"),
    "native_soft_net_test": ("gd", "NATIVE SOFT NET TEST RESULT"),
    "native_ball_test": ("gd", "NATIVE BALL TEST RESULT"),
    "net_render_test": ("gd", "NET RENDER TEST RESULT"),
    "net_contact_test": ("gd", "NET CONTACT TEST RESULT"),
    "collision_capture_test": ("gd", "COLLISION CAPTURE TEST RESULT"),
    "online_test": ("gd", "ONLINE TEST RESULT"),
    "online_main_test": ("gd", "ONLINE MAIN TEST RESULT"),
    "online_physics_test": ("gd", "ONLINE PHYSICS TEST RESULT"),
    "online_fault_test": ("gd", "ONLINE FAULT TEST RESULT"),
    "online_bot_test": ("gd", "ONLINE BOT TEST RESULT"),
}

# Godot 4.7.x built-in Jolt can run out of its fixed 2048-job pool during
# headless --fixed-fps runs. It is a known engine bug, not a project failure:
# https://github.com/godotengine/godot/issues/110724
JOLT_JOB_POOL_WARNING = (
    "WARNING: Jolt Physics job system exceeded the maximum number of jobs. "
    "This should not happen. Please report this. Waiting for jobs to become available..."
)
KNOWN_ENGINE_WARNINGS = {
    JOLT_JOB_POOL_WARNING: "godotengine/godot#110724",
}


def split_known_warnings(text):
    """Return diagnostics without known engine warnings and their counts."""
    kept = []
    ignored = {}
    for line in text.splitlines():
        warning = line.rstrip()
        if warning in KNOWN_ENGINE_WARNINGS:
            ignored[warning] = ignored.get(warning, 0) + 1
        else:
            kept.append(line)
    return "\n".join(kept), ignored


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--godot", default="godot")
    parser.add_argument("--fps", type=int, nargs="+", default=[90])
    parser.add_argument("--suite", choices=SUITES, action="append")
    options = parser.parse_args()
    output = ROOT / "tests/results"
    output.mkdir(parents=True, exist_ok=True)
    env = os.environ.copy()
    env.setdefault("XDG_CONFIG_HOME", str(ROOT / ".godot_localappdata"))
    env.setdefault("XDG_DATA_HOME", str(ROOT / ".godot_appdata"))
    failures = []
    ignored_warnings = []
    for fps in options.fps:
        suites = options.suite or list(SUITES)
        # Native registration is mandatory and always runs first.
        suites = ["native_physics_test", *(suite for suite in suites if suite != "native_physics_test")]
        for suite in suites:
            extension, result = SUITES[suite]
            # Liveness tests measure Time.get_ticks_usec(); fixed-fps advances
            # simulation without advancing wall time and cannot test silence.
            pacing = "--max-fps" if suite == "online_fault_test" else "--fixed-fps"
            command = [options.godot, "--headless", "--xr-mode", "off", "--debug", "--path", str(ROOT),
                       pacing, str(fps), "--script" if extension == "gd" else "--scene",
                       f"res://tests/{suite}.{extension}", "--", "--no-debug-log"]
            name = f"{suite}-native-{fps}"
            print(f"Running {name}", flush=True)
            try:
                run = subprocess.run(command, cwd=ROOT, env=env, text=True,
                                     stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=55)
                text = run.stdout
                (output / f"{name}.log").write_text(text)
                filtered_text, ignored = split_known_warnings(text)
                ignored_count = sum(ignored.values())
                errors = re.search(r"SCRIPT ERROR|Parse Error|Compile Error|FAIL:|WARNING:", filtered_text)
                other_errors = [line for line in filtered_text.splitlines() if line.startswith("ERROR:")
                                and "Failed to read the root certificate store" not in line]
                matched = re.search(re.escape(result) + r": ([1-9][0-9]*) checks, 0 failures", text)
                if run.returncode or errors or other_errors or not matched:
                    failures.append(name)
                    if ignored_count:
                        print(f"NOTE {name}: ignored {ignored_count} known Jolt job-pool warning(s) "
                              "(godotengine/godot#110724)", flush=True)
                    print(text, flush=True)
                else:
                    suffix = ""
                    if ignored_count:
                        suffix = f" [known Jolt job-pool warning ignored: {ignored_count}; godotengine/godot#110724]"
                        ignored_warnings.append((name, ignored_count))
                    print(f"PASS {name}: {matched.group(1)} checks{suffix}", flush=True)
            except subprocess.TimeoutExpired as error:
                failures.append(name)
                text = str(error.stdout or "") + str(error.stderr or "")
                (output / f"{name}.log").write_text(text)
                print(f"FAIL {name}: exceeded 55 seconds", flush=True)
    if ignored_warnings:
        print("Known engine warnings ignored: "
              + ", ".join(f"{name} x{count}" for name, count in ignored_warnings))
    print("Failed suites: " + ", ".join(failures) if failures else "All Godot suites passed.")
    return int(bool(failures))


if __name__ == "__main__":
    sys.exit(main())
