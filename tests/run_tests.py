#!/usr/bin/env python3
"""Cross-platform Godot regression runner with native/fallback coverage."""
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
}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--godot", default="godot")
    parser.add_argument("--backend", choices=["native", "gdscript", "all"], default="all")
    parser.add_argument("--fps", type=int, nargs="+", default=[90])
    parser.add_argument("--suite", choices=SUITES, action="append")
    options = parser.parse_args()
    output = ROOT / "tests/results"
    output.mkdir(parents=True, exist_ok=True)
    env = os.environ.copy()
    env.setdefault("XDG_CONFIG_HOME", str(ROOT / ".godot_localappdata"))
    env.setdefault("XDG_DATA_HOME", str(ROOT / ".godot_appdata"))
    backends = ["native", "gdscript"] if options.backend == "all" else [options.backend]
    failures = []
    for backend in backends:
        env["PINGPONG_PHYSICS"] = backend
        for fps in options.fps:
            suites = options.suite or list(SUITES)
            # Requiring native registration prevents a missing .so from silently
            # turning a native validation into a GDScript-only passing run.
            if backend == "native":
                suites = ["native_physics_test", *(suite for suite in suites if suite != "native_physics_test")]
            for suite in suites:
                if backend == "gdscript" and suite in ("native_physics_test", "native_ball_test", "collision_capture_test"):
                    continue
                extension, result = SUITES[suite]
                command = [options.godot, "--headless", "--xr-mode", "off", "--debug", "--path", str(ROOT),
                           "--fixed-fps", str(fps), "--script" if extension == "gd" else "--scene",
                           f"res://tests/{suite}.{extension}", "--", "--no-debug-log"]
                ball_mode = env.get("PINGPONG_BALL_BACKEND", "native")
                stage = f"-{ball_mode}" if backend == "native" and ball_mode in ("flight", "jolt") else ""
                name = f"{suite}-{backend}-{fps}{stage}"
                print(f"Running {name}", flush=True)
                try:
                    # Merge in the child process so warnings keep their position
                    # relative to assertions instead of appearing after all stdout.
                    run = subprocess.run(command, cwd=ROOT, env=env, text=True,
                                         stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=55)
                    text = run.stdout
                    (output / f"{name}.log").write_text(text)
                    errors = re.search(r"SCRIPT ERROR|Parse Error|Compile Error|FAIL:|WARNING:", text)
                    other_errors = [line for line in text.splitlines() if line.startswith("ERROR:")
                                    and "Failed to read the root certificate store" not in line]
                    matched = re.search(re.escape(result) + r": ([1-9][0-9]*) checks, 0 failures", text)
                    if run.returncode or errors or other_errors or not matched:
                        failures.append(name)
                        print(text, flush=True)
                    else:
                        print(f"PASS {name}: {matched.group(1)} checks", flush=True)
                except subprocess.TimeoutExpired as error:
                    failures.append(name)
                    text = str(error.stdout or "") + str(error.stderr or "")
                    (output / f"{name}.log").write_text(text)
                    print(f"FAIL {name}: exceeded 55 seconds", flush=True)
    print("Failed suites: " + ", ".join(failures) if failures else "All Godot suites passed.")
    return int(bool(failures))


if __name__ == "__main__":
    sys.exit(main())
