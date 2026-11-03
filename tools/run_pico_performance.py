#!/usr/bin/env python3
"""Capture PICO metrics over an explicitly selected ADB transport.

Configuration is backed up and restored; ordinary game data is left intact.
Use --seconds 0 with --keep-config to prepare an interactive capture.
"""
from __future__ import annotations

import argparse
import hashlib
import json
import signal
from pathlib import Path, PurePosixPath
import re
import shutil
import subprocess
import time
from datetime import datetime

ROOT = Path(__file__).resolve().parents[1]
PACKAGE = "com.miragevr.tt"
ACTIVITY = PACKAGE + "/com.godot.game.GodotAppLauncher"
REMOTE_CONFIG = "/sdcard/Android/data/com.miragevr.tt/files/performance.json"
REMOTE_TELEMETRY = "/sdcard/Android/data/com.miragevr.tt/files/physics_telemetry"


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--adb", default=shutil.which("adb") or str(Path.home() / "Android/Sdk/platform-tools/adb"))
    parser.add_argument("--serial", required=True, help="Explicit transport, e.g. 192.168.1.244:5555")
    parser.add_argument("--config", required=True, type=Path)
    parser.add_argument("--name", required=True)
    parser.add_argument("--seconds", type=int, default=125)
    parser.add_argument("--apk", type=Path, help="Optionally install this APK, retaining game data")
    parser.add_argument("--keep-config", action="store_true")
    parser.add_argument("--collect-telemetry", action="store_true")
    args = parser.parse_args()
    if not re.fullmatch(r"[A-Za-z0-9_-]+", args.name):
        parser.error("--name must contain only letters, digits, underscores and hyphens")
    if args.seconds < 0 or (args.seconds == 0 and not args.keep_config):
        parser.error("--seconds must be positive, or zero with --keep-config")
    config = args.config.resolve(strict=True)
    json.loads(config.read_text(encoding="utf-8"))
    out = ROOT / "tests/results" / (args.name + "-" + datetime.now().strftime("%Y%m%d-%H%M%S"))
    out.mkdir(parents=True, exist_ok=False)
    adb = [args.adb, "-s", args.serial]

    def command(*parts: str, check: bool = True) -> subprocess.CompletedProcess:
        return subprocess.run(adb + list(parts), capture_output=True, check=check, timeout=90)

    def text(*parts: str, check: bool = True) -> str:
        result = command(*parts, check=check)
        return result.stdout.decode("utf-8", errors="replace").strip()

    def save_text(name: str, *parts: str) -> None:
        result = command(*parts, check=False)
        (out / name).write_bytes(result.stdout + result.stderr)

    def wait_for_app_pid() -> str:
        deadline = time.monotonic() + 20
        while time.monotonic() < deadline:
            pid = text("shell", "pidof", PACKAGE, check=False)
            if pid:
                return pid
            time.sleep(0.25)
        raise RuntimeError("Game process did not start within 20 seconds; inspect device.log")

    def wait_for_probe_ready(pid: str) -> None:
        deadline = time.monotonic() + 20
        own_line = re.compile(r'\s' + re.escape(pid) + r'\s+\d+\s+\w\s+godot\s*:\s*(.*)')
        while time.monotonic() < deadline:
            messages = [match[1] for line in (out / "device.log").read_text(errors="replace").splitlines()
                        if (match := own_line.search(line))]
            errors = [message for message in messages if "ERROR:" in message]
            if errors:
                raise RuntimeError("Game initialization failed: " + errors[0] + "; inspect device.log")
            if any(message.startswith("PERF_EFFECTIVE ") for message in messages):
                metadata["probe_ready"] = True
                return
            time.sleep(0.25)
        raise RuntimeError("Game process started but performance probe never became ready; inspect device.log")

    if text("get-state", check=False) != "device" and ":" in args.serial:
        # Godot's Android exporter may stop its ADB server on exit. Reconnect
        # only the explicitly selected endpoint; never scan the local network.
        reconnect = subprocess.run([args.adb, "connect", args.serial], capture_output=True, timeout=20)
        print(reconnect.stdout.decode("utf-8", errors="replace").strip(), flush=True)
    if text("get-state", check=False) != "device":
        raise RuntimeError("Selected transport is not authorized/online")
    exists = command("shell", "ls", REMOTE_CONFIG, check=False)
    backup = None
    if exists.returncode == 0:
        backup = out / "original-performance.json"
        command("pull", REMOTE_CONFIG, str(backup))
    elif b"No such file or directory" not in exists.stderr + exists.stdout:
        raise RuntimeError("Cannot determine existing device configuration: " + (exists.stderr + exists.stdout).decode(errors="replace"))
    metadata = {
        "host_start": datetime.now().astimezone().isoformat(),
        "device_start": text("shell", "date", "+%Y-%m-%dT%H:%M:%S%z"),
        "serial": args.serial,
        "model": text("shell", "getprop", "ro.product.model"),
        "seconds": args.seconds,
        "config": json.loads(config.read_text(encoding="utf-8")),
        "original_config_present": backup is not None,
    }
    save_text("thermal-before.txt", "shell", "dumpsys", "thermalservice")
    save_text("battery-before.txt", "shell", "dumpsys", "battery")
    (out / "performance.json").write_bytes(config.read_bytes())
    stream = None
    uploaded = False

    def interrupted(_signum, _frame):
        raise KeyboardInterrupt("Capture interrupted; restoring device configuration")

    signal.signal(signal.SIGTERM, interrupted)
    log = (out / "device.log").open("wb")
    try:
        command("shell", "am", "force-stop", PACKAGE)
        if args.apk:
            apk = args.apk.resolve(strict=True)
            with apk.open("rb") as file:
                metadata["apk_sha256"] = hashlib.file_digest(file, "sha256").hexdigest()
            command("install", "-r", str(apk))
        command("push", str(config), REMOTE_CONFIG)
        uploaded = True
        # Start a live filtered stream; do not clear another session's logcat.
        stream = subprocess.Popen(adb + ["logcat", "-v", "threadtime", "-T", "1", "-s", "PxrMetric:I", "godot:I", "APxrRuntime:W", "xrt_session:W"], stdout=log, stderr=subprocess.STDOUT)
        command("shell", "am", "start", "-W", "-n", ACTIVITY)
        metadata["app_pid"] = wait_for_app_pid()
        wait_for_probe_ready(metadata["app_pid"])
        print("RESULTS", out, flush=True)
        start = time.monotonic()
        while time.monotonic() - start < args.seconds:
            time.sleep(min(10, max(0, args.seconds - (time.monotonic() - start))))
            print(f"PICO {args.serial}: {time.monotonic() - start:.0f}/{args.seconds}s", flush=True)
            if stream.poll() is not None:
                raise RuntimeError("Wireless logcat connection exited during capture")
        metadata["app_pid"] = text("shell", "pidof", PACKAGE)
        save_text("thermal-after.txt", "shell", "dumpsys", "thermalservice")
        save_text("battery-after.txt", "shell", "dumpsys", "battery")
        screen = command("exec-out", "screencap", "-p", check=False)
        if screen.returncode == 0 and screen.stdout.startswith(b"\x89PNG"):
            (out / "screen.png").write_bytes(screen.stdout)
        if args.collect_telemetry:
            result = command("pull", REMOTE_TELEMETRY, str(out / "physics_telemetry"), check=False)
            metadata["telemetry_pull_exit"] = result.returncode
        metadata["capture_completed"] = True
    finally:
        if stream is not None:
            stream.terminate()
            try:
                stream.wait(timeout=5)
            except subprocess.TimeoutExpired:
                stream.kill()
                stream.wait(timeout=5)
        log.close()
        if uploaded and not args.keep_config:
            command("shell", "am", "force-stop", PACKAGE)
            if backup is not None:
                command("push", str(backup), REMOTE_CONFIG)
            else:
                # Verify the exact absolute target before removing this run's config.
                if PurePosixPath(REMOTE_CONFIG).as_posix() != "/sdcard/Android/data/com.miragevr.tt/files/performance.json":
                    raise RuntimeError("Refusing unexpected configuration removal path")
                command("shell", "rm", "-f", "--", REMOTE_CONFIG)
            command("shell", "am", "start", "-n", ACTIVITY)
        metadata["host_end"] = datetime.now().astimezone().isoformat()
        (out / "run.json").write_text(json.dumps(metadata, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
    print("COMPLETE", out, flush=True)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
