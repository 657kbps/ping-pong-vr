#!/usr/bin/env python3
"""Provision PICO/Android headsets with online.json (relay endpoint) via adb."""
import argparse
import json
from pathlib import Path
import subprocess
import sys
import tempfile

PACKAGES = {
    "release": "com.miragevr.tt",
    "diagnostics": "com.miragevr.debug_tt",
}


def build_adb_prefix(adb: str, serial: str) -> list[str]:
    prefix = [adb]
    if serial:
        prefix.extend(["-s", serial])
    return prefix


def resolve_packages(mode: str, adb_prefix: list[str], dry_run: bool) -> list[str]:
    if mode == "release":
        return [PACKAGES["release"]]
    if mode == "diagnostics":
        return [PACKAGES["diagnostics"]]
    if mode == "both":
        return [PACKAGES["release"], PACKAGES["diagnostics"]]
    if dry_run:
        return [PACKAGES["release"]]
    completed = subprocess.run(
        [*adb_prefix, "shell", "pm", "list", "packages", "com.miragevr"],
        capture_output=True,
        text=True,
        check=False,
    )
    if completed.returncode != 0:
        raise RuntimeError(completed.stderr.strip() or "adb shell pm list packages failed")
    installed = []
    lines = {line.strip() for line in completed.stdout.splitlines()}
    for pkg in (PACKAGES["release"], PACKAGES["diagnostics"]):
        if f"package:{pkg}" in lines:
            installed.append(pkg)
    return installed or [PACKAGES["release"]]


def make_online_payload(relay: str) -> dict:
    # The relay is plain UDP: only the endpoint is provisioned.
    return {"relay": relay.strip()}


def push_to_device(
    relay: str,
    package_mode: str = "auto",
    adb: str = "adb",
    serial: str = "",
    dry_run: bool = False,
) -> dict:
    if not relay.strip():
        raise ValueError("--relay is required")

    adb_prefix = build_adb_prefix(adb, serial)
    packages = resolve_packages(package_mode, adb_prefix, dry_run)
    payload = make_online_payload(relay)

    commands: list[list[str]] = []
    with tempfile.TemporaryDirectory() as tmp_dir:
        config_file = Path(tmp_dir) / "online.json"
        config_file.write_text(json.dumps(payload, indent=4, ensure_ascii=False) + "\n", encoding="utf-8")
        for pkg in packages:
            remote_dir = f"/sdcard/Android/data/{pkg}/files"
            mkdir_cmd = [*adb_prefix, "shell", "mkdir", "-p", remote_dir]
            push_cfg_cmd = [*adb_prefix, "push", str(config_file), f"{remote_dir}/online.json"]
            commands.append(mkdir_cmd)
            commands.append(push_cfg_cmd)
            if not dry_run:
                subprocess.run(mkdir_cmd, check=True)
                subprocess.run(push_cfg_cmd, check=True)

    return {
        "packages": packages,
        "payload": payload,
        "commands": commands,
        "dry_run": dry_run,
    }


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--relay", required=True, help="Relay endpoint in host:port form, e.g. 49.235.191.8:31234")
    parser.add_argument("--package", choices=("auto", "release", "diagnostics", "both"), default="auto",
                        help="Target Android package(s) on headset")
    parser.add_argument("--adb", default="adb", help="adb executable path")
    parser.add_argument("--serial", default="", help="Optional adb device serial")
    parser.add_argument("--dry-run", action="store_true", help="Print generated config and adb commands without running adb")
    args = parser.parse_args(argv)
    try:
        summary = push_to_device(
            relay=args.relay,
            package_mode=args.package,
            adb=args.adb,
            serial=args.serial,
            dry_run=args.dry_run,
        )
    except Exception as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        return 1
    print(json.dumps(summary, indent=4, ensure_ascii=False))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
