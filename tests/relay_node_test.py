#!/usr/bin/env python3
"""Integration test: drive the Node.js relay (relay/dist/server.js) with real clients.

Starts the production relay as a child process, then runs the headless Godot
client in tests/relay_node_client.gd against it. Requires `node` and `godot` on
PATH (override with --node / --godot).
"""
import argparse
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import time

ROOT = Path(__file__).resolve().parent.parent
RELAY_DIST = ROOT / "relay" / "dist" / "server.js"
CLIENT = ROOT / "tests" / "relay_node_client.gd"
RESULT_LABEL = "RELAY NODE CLIENT RESULT"
READY_LABEL = "RELAY_SERVER_READY"


def start_relay(node: str, port: int) -> tuple[subprocess.Popen, int]:
    if not RELAY_DIST.exists():
        raise RuntimeError("missing relay/dist/server.js (run `cd relay && npm ci && npm run build`)")
    process = subprocess.Popen(
        [node, str(RELAY_DIST), "--port=%d" % port, "--bind=127.0.0.1"],
        cwd=ROOT,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
    )
    deadline = time.time() + 20
    while time.time() < deadline:
        line = process.stdout.readline()
        if not line:
            if process.poll() is not None:
                break
            continue
        if READY_LABEL in line:
            payload = json.loads(line[line.index(READY_LABEL) + len(READY_LABEL):].strip())
            return process, int(payload["port"])
    stderr = process.stderr.read() if process.poll() is not None else ""
    process.kill()
    raise RuntimeError("relay did not report %s: %s" % (READY_LABEL, stderr.strip()))


def run_client(godot: str, relay_port: int, fps: int) -> tuple[int, str]:
    env = dict(os.environ)
    env["PINGPONG_RELAY"] = "127.0.0.1:%d" % relay_port
    env["XDG_DATA_HOME"] = str(ROOT / ".godot_appdata")
    env["XDG_CONFIG_HOME"] = str(ROOT / ".godot_localappdata")
    completed = subprocess.run(
        [godot, "--headless", "--xr-mode", "off", "--fixed-fps", str(fps), "--path", ".",
         "--script", "res://tests/relay_node_client.gd"],
        cwd=ROOT,
        env=env,
        capture_output=True,
        text=True,
        timeout=180,
    )
    return completed.returncode, completed.stdout + completed.stderr


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--node", default=shutil.which("node") or "node")
    parser.add_argument("--godot", default=shutil.which("godot") or "godot")
    parser.add_argument("--fps", type=int, default=90)
    args = parser.parse_args()

    if not RELAY_DIST.exists():
        print("FAIL: missing relay/dist/server.js (run `cd relay && npm ci && npm run build`)", file=sys.stderr)
        return 1
    if shutil.which(args.node) is None and not Path(args.node).exists():
        print("FAIL: node not found (%s)" % args.node, file=sys.stderr)
        return 1
    if shutil.which(args.godot) is None and not Path(args.godot).exists():
        print("FAIL: godot not found (%s)" % args.godot, file=sys.stderr)
        return 1

    relay, port = start_relay(args.node, 0)
    try:
        code, output = run_client(args.godot, port, args.fps)
    finally:
        relay.terminate()
        try:
            relay.wait(timeout=10)
        except subprocess.TimeoutExpired:
            relay.kill()

    print(output.rstrip())
    match = re.search(r"%s: (\d+) checks, (\d+) failures" % re.escape(RESULT_LABEL), output)
    if match is None:
        print("FAIL: missing result banner", file=sys.stderr)
        return 1
    checks, failures = int(match.group(1)), int(match.group(2))
    if failures or code != 0 or checks == 0:
        print("FAIL: %d checks, %d failures (exit %d)" % (checks, failures, code), file=sys.stderr)
        return 1
    if re.search(r"^(WARNING|ERROR|SCRIPT ERROR):", output, re.MULTILINE):
        print("FAIL: engine diagnostics in output", file=sys.stderr)
        return 1
    print("RELAY NODE TEST: %d checks, 0 failures" % checks)
    return 0


if __name__ == "__main__":
    sys.exit(main())
