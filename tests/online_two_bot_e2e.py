#!/usr/bin/env python3
"""End-to-end online test: one real relay + two real bot processes.

Unlike the in-engine suites, this test does not share a process between the
two players. Each bot is a separate Godot process connected over real UDP to a
real Node.js relay, so it exercises process boundaries, wall-clock timers,
relay forwarding, reconnect tokens, and the full match/rematch lifecycle.

Network conditions are injected by the bot's in-process UDP proxy
(OnlineLatencyProxy): latency, jitter/reordering, random loss, duplication and
a scheduled full outage. The harness only drives processes and validates their
JSON event logs; it never touches game state directly.

Examples:
    python3 tests/online_two_bot_e2e.py
    python3 tests/online_two_bot_e2e.py --scenario outage_reconnect
    python3 tests/online_two_bot_e2e.py --godot /path/to/godot
"""

import argparse
from dataclasses import dataclass, field
import json
import math
import os
from pathlib import Path
import random
import re
import subprocess
import sys
import threading
import time

ROOT = Path(__file__).resolve().parents[1]
RELAY_SCRIPT = ROOT / "relay" / "dist" / "server.js"
RESULT_ROOT = ROOT / "tests" / "results" / "e2e-two-bot"
GODOT_BOT_SCENE = "res://scenes/online_bot.tscn"
DEFAULT_TIMEOUT = 240.0
START_GAP = 0.8


@dataclass
class NetProfile:
    latency_ms: int = 0
    jitter_ms: int = 0
    loss_percent: float = 0.0
    duplicate_percent: float = 0.0
    outage_after_start_ms: int = 0
    outage_ms: int = 0

    def args(self) -> list[str]:
        result = []
        if self.latency_ms:
            result.append(f"--latency-ms={self.latency_ms}")
        if self.jitter_ms:
            result.append(f"--jitter-ms={self.jitter_ms}")
        if self.loss_percent:
            result.append(f"--loss-percent={self.loss_percent}")
        if self.duplicate_percent:
            result.append(f"--duplicate-percent={self.duplicate_percent}")
        if self.outage_ms:
            result.append(f"--outage-after-start-ms={self.outage_after_start_ms}")
            result.append(f"--outage-ms={self.outage_ms}")
        return result

    def label(self) -> str:
        parts = []
        if self.latency_ms:
            parts.append(f"rtt={self.latency_ms}ms")
        if self.jitter_ms:
            parts.append(f"jitter=±{self.jitter_ms}ms")
        if self.loss_percent:
            parts.append(f"loss={self.loss_percent:g}%")
        if self.duplicate_percent:
            parts.append(f"dup={self.duplicate_percent:g}%")
        if self.outage_ms:
            parts.append(f"outage={self.outage_ms}ms@{self.outage_after_start_ms}ms")
        return ", ".join(parts) if parts else "clean"


@dataclass
class Scenario:
    name: str
    creator: NetProfile
    joiner: NetProfile
    creator_difficulty: int = 6
    joiner_difficulty: int = 1
    wins: int = 1
    once: bool = True
    join_first: bool = False
    matches: int = 1
    expect_reconnect: bool = False
    expect_reconnect_success: bool = True
    reconnect_role: str = "creator"
    expected_failure_role: str = ""
    idle_joiner: bool = False
    pacing: str = "realtime"
    cross_visual: bool = False
    creator_extra_args: list[str] = field(default_factory=list)
    joiner_extra_args: list[str] = field(default_factory=list)
    description: str = ""


@dataclass
class ProcessResult:
    name: str
    command: list[str]
    log_path: Path
    lines: list[str] = field(default_factory=list)
    returncode: int | None = None

    def text(self) -> str:
        return "\n".join(self.lines)


class LoggedProcess:
    def __init__(self, name: str, command: list[str], env: dict, log_path: Path):
        self.result = ProcessResult(name=name, command=command, log_path=log_path)
        self._log = log_path.open("w", encoding="utf-8")
        self._lock = threading.Lock()
        self._proc = subprocess.Popen(
            command,
            cwd=ROOT,
            env=env,
            stdin=subprocess.DEVNULL,
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
            text=True,
            bufsize=1,
        )
        self._thread = threading.Thread(target=self._pump, daemon=True)
        self._thread.start()

    def _pump(self) -> None:
        assert self._proc.stdout is not None
        for raw in self._proc.stdout:
            line = raw.rstrip("\n")
            with self._lock:
                self.result.lines.append(line)
                self._log.write(line + "\n")
                self._log.flush()

    def poll(self) -> int | None:
        code = self._proc.poll()
        if code is not None:
            self.result.returncode = code
        return code

    def wait(self, timeout: float) -> int:
        code = self._proc.wait(timeout=timeout)
        self.result.returncode = code
        self._thread.join(timeout=2.0)
        return code

    def stop(self, grace: float = 2.0) -> int | None:
        if self._proc.poll() is None:
            self._proc.terminate()
            try:
                self._proc.wait(timeout=grace)
            except subprocess.TimeoutExpired:
                self._proc.kill()
                self._proc.wait(timeout=grace)
        self.result.returncode = self._proc.returncode
        self._thread.join(timeout=2.0)
        self._log.close()
        return self.result.returncode

    def close_log(self) -> None:
        if not self._log.closed:
            self._log.close()

    def lines_snapshot(self) -> list[str]:
        with self._lock:
            return list(self.result.lines)

    def has_event(self, event: str) -> bool:
        return any(line.startswith(event + " ") for line in self.lines_snapshot())

    def events(self, event: str) -> list[dict]:
        parsed = []
        prefix = event + " "
        for line in self.lines_snapshot():
            if line.startswith(prefix):
                try:
                    parsed.append(json.loads(line[len(prefix):]))
                except json.JSONDecodeError:
                    parsed.append({"raw": line})
        return parsed


def wait_until(predicate, timeout: float, poll: float = 0.05) -> bool:
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        if predicate():
            return True
        time.sleep(poll)
    return bool(predicate())


def start_relay(node: str, env: dict, out_dir: Path, scenario: str) -> tuple[LoggedProcess, int, Path]:
    log_path = out_dir / f"{scenario}-relay.log"
    process = LoggedProcess(
        "relay",
        [node, str(RELAY_SCRIPT), "--port=0", "--bind=127.0.0.1"],
        env,
        log_path,
    )
    ready = wait_until(lambda: process.has_event("RELAY_SERVER_READY"), 10.0)
    if not ready:
        process.stop()
        raise RuntimeError(f"relay did not become ready:\n{process.result.text()}")
    ready_lines = [line for line in process.lines_snapshot() if line.startswith("RELAY_SERVER_READY ")]
    payload = json.loads(ready_lines[-1][len("RELAY_SERVER_READY "):])
    return process, int(payload["port"]), log_path


def bot_command(godot: str, relay_port: int, scenario: Scenario, role: str) -> list[str]:
    difficulty = scenario.creator_difficulty if role == "creator" else scenario.joiner_difficulty
    profile = scenario.creator if role == "creator" else scenario.joiner
    command = [
        godot,
        "--headless",
        "--xr-mode",
        "off",
        "--path",
        str(ROOT),
    ]
    if scenario.pacing == "fixed":
        command.extend(["--fixed-fps", "90"])
    command.extend([
        "--scene",
        GODOT_BOT_SCENE,
        "--",
        f"--relay=127.0.0.1:{relay_port}",
        f"--wins={scenario.wins}",
        f"--difficulty={difficulty}",
        "--create" if role == "creator" else "--join",
    ])
    if scenario.pacing == "realtime":
        command.append("--bot-fps=90")
    if role == "joiner" and scenario.idle_joiner:
        command.append("--idle-returns")
    if scenario.once:
        command.append("--once")
    command.extend(profile.args())
    command.extend(scenario.creator_extra_args if role == "creator" else scenario.joiner_extra_args)
    return command



def start_bot(godot: str, relay_port: int, scenario: Scenario, role: str,
              env: dict, out_dir: Path) -> LoggedProcess:
    log_path = out_dir / f"{scenario.name}-{role}.log"
    return LoggedProcess(
        role,
        bot_command(godot, relay_port, scenario, role),
        env,
        log_path,
    )


def compact_process_lines(lines: list[str], limit: int = 40) -> str:
    interesting = [
        line for line in lines
        if any(token in line for token in (
            "ONLINE_BOT_", "SCRIPT ERROR", "Parse Error", "Compile Error",
            "ERROR:", "RELAY_ERROR", "RELAY_WARN", "FAIL:",
        ))
    ]
    selected = interesting[-limit:] if len(interesting) > limit else interesting
    return "\n".join(selected)


def process_errors(lines: list[str]) -> list[str]:
    errors = []
    ignored = (
        "Jolt Physics job system exceeded the maximum number of jobs",
        "Failed to read the root certificate store",
        "Failed to open 'user://logs/",
        "Failed to open log file for writing",
        "ERROR: Condition \"!is_inside_tree()\" is true",
    )
    for line in lines:
        if not any(token in line for token in (
            "SCRIPT ERROR", "Parse Error", "Compile Error", "ERROR:", "FAIL:",
            "RELAY_ERROR", "RELAY_WARN",
        )):
            continue
        if any(token in line for token in ignored):
            continue
        errors.append(line)
    return errors


def start_count(process: LoggedProcess) -> int:
    return len(process.events("ONLINE_BOT_MATCH_STARTED")) + \
        len(process.events("ONLINE_BOT_MATCH_RESTARTED"))


def deciding_score_index(process: LoggedProcess, wins: int) -> int:
    """Line index of the last score that wins a game, or -1."""
    deciding = -1
    for index, line in enumerate(process.result.lines):
        if line.startswith("ONLINE_BOT_MATCH_STARTED ") \
                or line.startswith("ONLINE_BOT_MATCH_RESTARTED "):
            deciding = -1
            continue
        if not line.startswith("ONLINE_BOT_SCORE "):
            continue
        try:
            score = json.loads(line[len("ONLINE_BOT_SCORE "):])
        except json.JSONDecodeError:
            continue
        games = score.get("games") or [0, 0]
        if max(int(games[0]), int(games[1])) >= wins:
            deciding = index
    return deciding


def peer_disconnect_before_result(process: LoggedProcess, wins: int) -> bool:
    deciding = deciding_score_index(process, wins)
    for index, line in enumerate(process.result.lines):
        if not line.startswith("ONLINE_BOT_PEER_DISCONNECTED "):
            continue
        if deciding < 0 or index < deciding:
            return True
    return False


def validate_common(scenario: Scenario, creator: LoggedProcess, joiner: LoggedProcess,
                    relay: LoggedProcess) -> list[str]:
    failures = []
    relay_lines = relay.lines_snapshot()
    relay_errors = process_errors(relay_lines)
    if relay_errors:
        failures.append("relay errors: " + " | ".join(relay_errors[:5]))
    for process in (creator, joiner):
        failed_role = process.result.name == scenario.expected_failure_role
        lines = process.lines_snapshot()
        if failed_role:
            lines = [line for line in lines if not line.startswith("ONLINE_BOT_RELAY_ERROR ")]
        errors = process_errors(lines)
        if errors:
            failures.append(f"{process.result.name} errors: " + " | ".join(errors[:5]))
        starts = start_count(process)
        if starts < (1 if failed_role else scenario.matches):
            failures.append(f"{process.result.name} saw {starts} match start(s), expected "
                            f"{1 if failed_role else scenario.matches}")
        finishes = process.events("ONLINE_BOT_MATCH_FINISHED")
        if failed_role:
            if process.result.returncode == 0:
                failures.append(f"{process.result.name} was expected to fail but exited 0")
            if not process.events("ONLINE_BOT_RELAY_ERROR"):
                failures.append(f"{process.result.name} did not report a terminal relay error")
            if process.events("ONLINE_BOT_REMATCH_READY"):
                failures.append(f"{process.result.name} requested a rematch after a terminal failure")
            continue
        if len(finishes) < scenario.matches:
            failures.append(f"{process.result.name} saw {len(finishes)} match finish(es), expected {scenario.matches}")
        elif len(finishes) > scenario.matches:
            failures.append(f"{process.result.name} saw {len(finishes)} match finish(es), expected exactly {scenario.matches}")
        total_points = 0
        for finish in finishes[:scenario.matches]:
            scores = finish.get("scores") or [0, 0]
            total_points += int(scores[0]) + int(scores[1])
            games = finish.get("games") or [0, 0]
            if max(int(games[0]), int(games[1])) < scenario.wins:
                failures.append(f"{process.result.name} finished without reaching {scenario.wins} game(s): {games}")
        score_events = len(process.events("ONLINE_BOT_SCORE"))
        if score_events != total_points:
            failures.append(
                f"{process.result.name} emitted {score_events} score event(s) for {total_points} point(s)")
        summaries = process.events("ONLINE_BOT_SUMMARY")
        if summaries:
            session = summaries[-1].get("session", {})
            if int(session.get("packets_sent", 0)) <= 0 or int(session.get("packets_received", 0)) <= 0:
                failures.append(f"{process.result.name} summary has no packet traffic")
            if int(session.get("ball_packets_sent", 0)) <= 0:
                failures.append(f"{process.result.name} summary has no ball snapshots")
            if not session.get("connected"):
                failures.append(f"{process.result.name} summary is not connected at match end")
            # peer_connected is intentionally not required at exit: in a
            # one-shot match the winner may close its session a few ms before
            # the loser processes its own GAME_OVER.
            expects_reconnect = scenario.expect_reconnect and process.result.name == scenario.reconnect_role
            if expects_reconnect:
                if int(session.get("reconnect_attempt", 0)) < 1:
                    failures.append(f"{process.result.name} summary shows no reconnect attempt")
            elif int(session.get("reconnect_attempt", 0)) != 0:
                failures.append(f"{process.result.name} unexpectedly reconnected")
        for event in process.events("ONLINE_BOT_RELAY_ERROR"):
            failures.append(f"{process.result.name} relay error event: {event}")
    if scenario.once:
        for process in (creator, joiner):
            failed_role = process.result.name == scenario.expected_failure_role
            if failed_role:
                if process.result.returncode == 0:
                    failures.append(f"{process.result.name} exit code 0, expected a failure")
            elif process.result.returncode != 0:
                failures.append(f"{process.result.name} exit code {process.result.returncode}, expected 0")
    if scenario.join_first and not joiner.events("ONLINE_BOT_WAITING"):
        failures.append("join race did not exercise the room-list waiting path")
    return failures


def validate_scores(scenario: Scenario, creator: LoggedProcess, joiner: LoggedProcess) -> list[str]:
    failures = []
    creator_finishes = creator.events("ONLINE_BOT_MATCH_FINISHED")
    joiner_finishes = joiner.events("ONLINE_BOT_MATCH_FINISHED")
    count = min(len(creator_finishes), len(joiner_finishes), scenario.matches)
    for index in range(count):
        first = creator_finishes[index]
        second = joiner_finishes[index]
        if bool(first.get("bot_won")) == bool(second.get("bot_won")):
            failures.append(f"match {index + 1}: both bots reported bot_won={first.get('bot_won')}")
        if first.get("games") != second.get("games"):
            failures.append(f"match {index + 1}: games mismatch {first.get('games')} vs {second.get('games')}")
        if first.get("scores") != second.get("scores"):
            failures.append(f"match {index + 1}: scores mismatch {first.get('scores')} vs {second.get('scores')}")
    # The relay must never jump the winning score backwards within one match;
    # a same-room rematch legitimately resets both score counters.
    for process in (creator, joiner):
        previous_total = -1
        previous_games = [0, 0]
        for line in process.result.lines:
            if line.startswith("ONLINE_BOT_MATCH_STARTED ") \
                    or line.startswith("ONLINE_BOT_MATCH_RESTARTED "):
                previous_total = -1
                previous_games = [0, 0]
                continue
            if not line.startswith("ONLINE_BOT_SCORE "):
                continue
            try:
                score = json.loads(line[len("ONLINE_BOT_SCORE "):])
            except json.JSONDecodeError:
                continue
            scores = score.get("scores") or [0, 0]
            games = score.get("games") or [0, 0]
            total = int(scores[0]) + int(scores[1])
            if total < previous_total:
                failures.append(f"{process.result.name} score regressed: {scores}")
            if int(games[0]) < previous_games[0] or int(games[1]) < previous_games[1]:
                failures.append(f"{process.result.name} games regressed: {games}")
            previous_total = total
            previous_games = [int(games[0]), int(games[1])]
    return failures


def finite_number(value) -> bool:
    return isinstance(value, (int, float)) and math.isfinite(float(value))


def vec3_ok(value) -> bool:
    return isinstance(value, (list, tuple)) and len(value) == 3 and all(finite_number(v) for v in value)


def quat_ok(value) -> bool:
    if not (isinstance(value, (list, tuple)) and len(value) == 4
            and all(finite_number(v) for v in value)):
        return False
    length_sq = sum(float(v) * float(v) for v in value)
    return abs(length_sq - 1.0) <= 0.05


def in_box(position, low, high) -> bool:
    return all(low[i] <= float(position[i]) <= high[i] for i in range(3))


def mirror_vec(position) -> list[float]:
    return [-float(position[0]), float(position[1]), -float(position[2])]


def median(values: list[float]) -> float:
    if not values:
        return 0.0
    ordered = sorted(values)
    return ordered[len(ordered) // 2]


def percentile(values: list[float], fraction: float) -> float:
    if not values:
        return 0.0
    ordered = sorted(values)
    index = min(len(ordered) - 1, max(0, int(round((len(ordered) - 1) * fraction))))
    return ordered[index]


def validate_visual(scenario: Scenario, creator: LoggedProcess,
                    joiner: LoggedProcess) -> tuple[list[str], dict]:
    failures = []
    metrics = {}
    active_phases = {2, 3, 4, 5}
    # The bot's table-only world has no arena floor/walls. During RALLY the
    # ball must stay on/above the table half; after POINT/GAME_OVER it may keep
    # falling off the stage, which is not a display bug in the real arena.
    rally_ball_low = (-10.0, -0.5, -8.5)
    rally_ball_high = (10.0, 8.0, 8.5)
    loose_ball_low = (-20.0, -20.0, -20.0)
    loose_ball_high = (20.0, 20.0, 20.0)
    local_low = (-0.4, -0.4, -3.2)
    local_high = (3.4, 2.6, 3.2)
    remote_low = (-3.4, -0.4, -3.2)
    remote_high = (0.4, 2.6, 3.2)
    global_remote_motion = 0.0
    global_ball_motion = 0.0
    per_process = {}

    for process in (creator, joiner):
        samples = process.events("ONLINE_BOT_VISUAL")
        if not samples:
            failures.append(f"{process.result.name} produced no visual probe samples")
            continue
        ball_visible_samples = 0
        ball_active_samples = 0
        paddle_visible_samples = 0
        remote_visible_samples = 0
        remote_pose_samples = 0
        previous_ball = None
        previous_remote = None
        process_ball_motion = 0.0
        process_remote_motion = 0.0
        for sample in samples:
            phase = int(sample.get("phase", -1))
            ball = sample.get("ball") or {}
            paddle = sample.get("paddle") or {}
            remote = sample.get("remote") or {}
            if not vec3_ok(ball.get("pos")) or not vec3_ok(ball.get("vel")) \
                    or not vec3_ok(ball.get("spin")):
                failures.append(f"{process.result.name} visual probe has a non-finite ball state")
                break
            if not vec3_ok(paddle.get("pos")) or not quat_ok(paddle.get("rot")):
                failures.append(f"{process.result.name} visual probe has a non-finite local paddle pose")
                break
            if not vec3_ok(remote.get("pos")) or not vec3_ok(remote.get("target_pos")) \
                    or not quat_ok(remote.get("rot")):
                failures.append(f"{process.result.name} visual probe has a non-finite remote paddle pose")
                break

            ball_pos = ball["pos"]
            ball_visible = bool(ball.get("visible"))
            ball_active = bool(ball.get("active"))
            if ball_visible:
                ball_visible_samples += 1
                if not bool(ball.get("mesh_visible")):
                    failures.append(f"{process.result.name} ball root is visible but its mesh is hidden")
                    break
                if float(ball.get("alpha", 0.0)) < 0.9:
                    failures.append(f"{process.result.name} visible ball alpha is {ball.get('alpha')}")
                    break
                if phase in (2, 3):
                    if not in_box(ball_pos, rally_ball_low, rally_ball_high):
                        failures.append(f"{process.result.name} live ball is outside the play area: {ball_pos}")
                        break
                elif not in_box(ball_pos, loose_ball_low, loose_ball_high):
                    failures.append(f"{process.result.name} visible ball has an invalid position: {ball_pos}")
                    break
            if phase in active_phases and ball_active:
                ball_active_samples += 1
                if not ball_visible:
                    failures.append(f"{process.result.name} active ball at phase {phase} is invisible")
                    break
                if previous_ball is not None:
                    process_ball_motion = max(process_ball_motion,
                                              math.dist(ball_pos, previous_ball))
                previous_ball = ball_pos
            else:
                previous_ball = None

            if bool(paddle.get("visible")) and phase in active_phases:
                paddle_visible_samples += 1
                if not in_box(paddle["pos"], local_low, local_high):
                    failures.append(f"{process.result.name} local paddle outside its half: {paddle['pos']}")
                    break

            if bool(remote.get("visible")) and bool(remote.get("has_pose")) and phase in active_phases:
                remote_visible_samples += 1
                if bool(remote.get("paddle_visible")):
                    remote_pose_samples += 1
                if not in_box(remote["pos"], remote_low, remote_high):
                    failures.append(f"{process.result.name} remote paddle outside opponent half: {remote['pos']}")
                    break
                if previous_remote is not None:
                    process_remote_motion = max(process_remote_motion,
                                                math.dist(remote["pos"], previous_remote))
                previous_remote = remote["pos"]
            else:
                previous_remote = None

        global_ball_motion = max(global_ball_motion, process_ball_motion)
        global_remote_motion = max(global_remote_motion, process_remote_motion)
        per_process[process.result.name] = {
            "samples": len(samples),
            "ball_visible_samples": ball_visible_samples,
            "ball_active_samples": ball_active_samples,
            "ball_motion": round(process_ball_motion, 4),
            "paddle_visible_samples": paddle_visible_samples,
            "remote_pose_samples": remote_pose_samples,
            "remote_motion": round(process_remote_motion, 4),
        }
        if paddle_visible_samples <= 0:
            failures.append(f"{process.result.name} never rendered a visible local paddle")
        if remote_pose_samples <= 0:
            failures.append(f"{process.result.name} never received a visible remote paddle pose")
        if process_ball_motion <= 0.02 and phase in active_phases:
            # The last sample phase may be lobby; only fail if the process saw
            # an active ball at all.
            if ball_active_samples > 0:
                failures.append(f"{process.result.name} ball did not move across visual samples")

    if global_ball_motion <= 0.02:
        failures.append("neither client observed a moving ball")
    if global_remote_motion <= 0.02:
        failures.append("neither client observed a moving remote paddle")

    if scenario.cross_visual:
        creator_samples = creator.events("ONLINE_BOT_VISUAL")
        joiner_samples = joiner.events("ONLINE_BOT_VISUAL")
        paddle_errors = []
        held_ball_errors = []
        for first, second in ((creator_samples, joiner_samples),
                              (joiner_samples, creator_samples)):
            for sample in first:
                t_ms = int(sample.get("t_ms", 0))
                nearest = min(second, key=lambda other: abs(int(other.get("t_ms", 0)) - t_ms),
                              default=None)
                if nearest is None or abs(int(nearest.get("t_ms", 0)) - t_ms) > 150:
                    continue
                phase = int(sample.get("phase", -1))
                if phase not in active_phases:
                    continue
                paddle = sample.get("paddle") or {}
                remote = nearest.get("remote") or {}
                if bool(paddle.get("visible")) and bool(remote.get("visible")) \
                        and bool(remote.get("has_pose")) and vec3_ok(paddle.get("pos")) \
                        and vec3_ok(remote.get("pos")):
                    paddle_errors.append(math.dist(mirror_vec(paddle["pos"]), remote["pos"]))
                ball = sample.get("ball") or {}
                other_ball = nearest.get("ball") or {}
                if phase == 2 and bool(ball.get("held")) and bool(other_ball.get("held")) \
                        and bool(ball.get("visible")) and bool(other_ball.get("visible")) \
                        and vec3_ok(ball.get("pos")) and vec3_ok(other_ball.get("pos")) \
                        and vec3_ok(ball.get("vel")) and vec3_ok(other_ball.get("vel")):
                    # Compare the settled hold, not the moving toss: the
                    # 100 ms probe grid would otherwise compare different
                    # points of a fast toss and overstate the visual error.
                    speed = math.sqrt(sum(float(v) * float(v) for v in ball["vel"]))
                    other_speed = math.sqrt(sum(float(v) * float(v) for v in other_ball["vel"]))
                    if speed < 0.30 and other_speed < 0.30:
                        held_ball_errors.append(math.dist(mirror_vec(ball["pos"]), other_ball["pos"]))
        metrics["cross"] = {
            "paddle_pairs": len(paddle_errors),
            "paddle_median_error": round(median(paddle_errors), 4),
            "paddle_p95_error": round(percentile(paddle_errors, 0.95), 4),
            "held_ball_pairs": len(held_ball_errors),
            "held_ball_median_error": round(median(held_ball_errors), 4),
            "held_ball_p95_error": round(percentile(held_ball_errors, 0.95), 4),
        }
        if len(paddle_errors) < 10:
            failures.append(f"too few cross-client paddle pose pairs: {len(paddle_errors)}")
        elif median(paddle_errors) > 0.08 or percentile(paddle_errors, 0.95) > 0.30:
            failures.append("cross-client paddle poses diverge: "
                            f"median={median(paddle_errors):.3f} p95={percentile(paddle_errors, 0.95):.3f}")
        if len(held_ball_errors) >= 5 and (
                median(held_ball_errors) > 0.03 or percentile(held_ball_errors, 0.95) > 0.10):
            failures.append("served ball anchor mirrors incorrectly: "
                            f"median={median(held_ball_errors):.3f} "
                            f"p95={percentile(held_ball_errors, 0.95):.3f}")

    metrics["per_process"] = per_process
    metrics["ball_motion"] = round(global_ball_motion, 4)
    metrics["remote_motion"] = round(global_remote_motion, 4)
    return failures, metrics


def validate_voice(scenario: Scenario, creator: LoggedProcess,
                   joiner: LoggedProcess) -> tuple[list[str], dict]:
    failures = []
    if "--voice-send" not in scenario.creator_extra_args and "--voice-recv" not in scenario.joiner_extra_args:
        return failures, {}
    sender = next(iter(creator.events("ONLINE_BOT_VOICE_SUMMARY")), None)
    receiver = next(iter(joiner.events("ONLINE_BOT_VOICE_SUMMARY")), None)
    metrics = {"sender": sender or {}, "receiver": receiver or {}}
    if sender is None:
        failures.append("voice sender produced no summary")
    else:
        if not sender.get("send"):
            failures.append("voice sender summary has send=false")
        if int(sender.get("packets_sent", 0)) < 100:
            failures.append(f"voice sender sent only {sender.get('packets_sent')} packets")
        if int(sender.get("session_voice_tx", 0)) < 100:
            failures.append("session did not count the synthetic voice packets")
    if receiver is None:
        failures.append("voice receiver produced no summary")
    else:
        if not receiver.get("recv"):
            failures.append("voice receiver summary has recv=false")
        if int(receiver.get("packets_received", 0)) < 50:
            failures.append(f"voice receiver got only {receiver.get('packets_received')} packets")
        if int(receiver.get("session_voice_rx", 0)) < 50:
            failures.append("session did not count received voice packets")
        if int(receiver.get("snr_samples", 0)) < 50:
            failures.append("voice receiver decoded too few frames for SNR")
        if float(receiver.get("snr_min", 0.0)) < 15.0:
            failures.append(f"decoded voice SNR too low: {receiver.get('snr_min')}")
        if float(receiver.get("snr_avg", 0.0)) < 18.0:
            failures.append(f"average decoded voice SNR too low: {receiver.get('snr_avg')}")
        if int(receiver.get("queue_bytes", 0)) <= 0:
            failures.append("voice receiver never queued decoded PCM")
    return failures, metrics


def validate_reconnect(scenario: Scenario, creator: LoggedProcess, joiner: LoggedProcess) -> list[str]:
    failures = []
    all_lines = []
    for process in (creator, joiner):
        all_lines.extend(process.lines_snapshot())
    reconnecting = any(line.startswith("ONLINE_BOT_RECONNECTING ") for line in all_lines)
    reconnected = any(line.startswith("ONLINE_BOT_RECONNECTED ") for line in all_lines)
    peer_left = any(line.startswith("ONLINE_BOT_PEER_DISCONNECTED ") for line in all_lines)
    if scenario.expect_reconnect:
        if not reconnecting:
            failures.append("expected a client-side reconnect attempt, saw none")
        if scenario.expect_reconnect_success:
            if not reconnected:
                failures.append("expected a successful reconnect, saw none")
            if not peer_left:
                failures.append("expected the healthy peer to observe PEER_LEFT")
            # A reconnect must happen before the match finishes; otherwise the
            # return value was not actually exercised.
            for process in (creator, joiner):
                reconnect_at = next((i for i, line in enumerate(process.result.lines)
                                     if line.startswith("ONLINE_BOT_RECONNECTED ")), -1)
                finish_at = next((i for i, line in enumerate(process.result.lines)
                                  if line.startswith("ONLINE_BOT_MATCH_FINISHED ")), -1)
                if reconnect_at >= 0 and finish_at >= 0 and finish_at < reconnect_at:
                    failures.append(f"{process.result.name} finished before reconnecting")
        else:
            if not peer_left:
                failures.append("expected the healthy peer to observe PEER_LEFT before expiry")
            if reconnected:
                failures.append("unexpected successful reconnect after the grace window expired")
    else:
        if reconnecting:
            failures.append("unexpected reconnect attempt on a healthy network")
        # A one-shot peer exits as soon as it sees GAME_OVER; the other side
        # may receive PEER_LEFT a few milliseconds before its own MATCH result.
        # Only a disconnect before the deciding point is a real flap.
        for process in (creator, joiner):
            if peer_disconnect_before_result(process, scenario.wins):
                failures.append(f"{process.result.name} lost its peer before the deciding point")
        if any(line.startswith("ONLINE_BOT_PEER_RECONNECTED ") for line in all_lines):
            failures.append("unexpected peer-reconnect event on a healthy network")
    return failures


SCENARIOS = [
    Scenario(
        name="clean",
        creator=NetProfile(),
        joiner=NetProfile(),
        matches=1,
        pacing="fixed",
        description="localhost control run, both AIs returning in an unthrottled fixed-step process",
    ),
    Scenario(
        name="latency_jitter",
        creator=NetProfile(latency_ms=120, jitter_ms=40),
        joiner=NetProfile(latency_ms=80, jitter_ms=60),
        matches=1,
        description="bidirectional RTT + jitter/reordering",
        idle_joiner=True,
    ),
    Scenario(
        name="loss_duplicate",
        creator=NetProfile(jitter_ms=30, loss_percent=4.0, duplicate_percent=2.0),
        joiner=NetProfile(jitter_ms=50, loss_percent=4.0, duplicate_percent=2.0),
        matches=1,
        description="lossy/reordered snapshots with reliable retransmission",
        idle_joiner=True,
    ),
    Scenario(
        name="outage_reconnect",
        creator=NetProfile(latency_ms=30, jitter_ms=10,
                           outage_after_start_ms=5000, outage_ms=6000),
        joiner=NetProfile(latency_ms=30, jitter_ms=10),
        matches=1,
        expect_reconnect=True,
        description="6 s blackout, token reconnect and PAUSED resume",
        idle_joiner=True,
    ),
    Scenario(
        name="join_race",
        creator=NetProfile(),
        joiner=NetProfile(),
        join_first=True,
        matches=1,
        description="joiner starts before the room exists and waits on the room list",
        idle_joiner=True,
    ),
    Scenario(
        name="loss_heavy",
        creator=NetProfile(jitter_ms=60, loss_percent=12.0, duplicate_percent=3.0),
        joiner=NetProfile(jitter_ms=80, loss_percent=12.0, duplicate_percent=3.0),
        matches=1,
        description="heavy loss/duplication: reliable retransmit and snapshot gaps",
        idle_joiner=True,
    ),
    Scenario(
        name="rematch",
        creator=NetProfile(),
        joiner=NetProfile(),
        once=False,
        matches=2,
        description="both bots request a same-room rematch after GAME_OVER",
        idle_joiner=True,
    ),
    Scenario(
        name="latency_extreme",
        creator=NetProfile(),
        joiner=NetProfile(latency_ms=300, jitter_ms=80),
        matches=1,
        description="one side at ~300 ms RTT: delayed HIT/ball/PingBall path",
        idle_joiner=True,
    ),
    Scenario(
        name="outage_expired",
        creator=NetProfile(latency_ms=30, jitter_ms=10,
                           outage_after_start_ms=4000, outage_ms=55000),
        joiner=NetProfile(latency_ms=30, jitter_ms=10),
        matches=1,
        expect_reconnect=True,
        expect_reconnect_success=False,
        expected_failure_role="creator",
        description="outage beyond the 45 s grace window: creator expires, peer wins by forfeit",
        idle_joiner=True,
    ),
    Scenario(
        name="visual_state",
        creator=NetProfile(),
        joiner=NetProfile(),
        matches=1,
        idle_joiner=True,
        cross_visual=True,
        description="ball mesh/visibility and both paddles' poses, including cross-client mirroring",
    ),
    Scenario(
        name="voice_audio",
        creator=NetProfile(latency_ms=80, jitter_ms=30, loss_percent=4.0, duplicate_percent=2.0),
        joiner=NetProfile(latency_ms=80, jitter_ms=30, loss_percent=4.0, duplicate_percent=2.0),
        matches=1,
        idle_joiner=True,
        creator_extra_args=["--voice-send"],
        joiner_extra_args=["--voice-recv"],
        description="synthetic 440 Hz ADPCM/FEC voice through the real relay under loss/jitter",
    ),
]

SCENARIO_ORDER = [scenario.name for scenario in SCENARIOS]


def run_scenario(scenario: Scenario, args, env: dict) -> dict:
    out_dir = args.out_dir / scenario.name
    out_dir.mkdir(parents=True, exist_ok=True)
    started = time.monotonic()
    result = {
        "scenario": scenario.name,
        "description": scenario.description or "",
        "creator_profile": scenario.creator.label(),
        "joiner_profile": scenario.joiner.label(),
        "status": "FAIL",
        "duration_s": 0.0,
        "log_dir": str(out_dir),
        "failures": [],
        "notes": [],
        "creator_events": {},
        "joiner_events": {},
        "relay_events": {},
    }
    relay = creator = joiner = None
    try:
        relay, relay_port, _ = start_relay(args.node, env, out_dir, scenario.name)
        result["relay_port"] = relay_port
        result["room"] = "auto"
        print(f"\n=== {scenario.name}: {scenario.creator.label()} | {scenario.joiner.label()} ===")
        print(f"  relay 127.0.0.1:{relay_port} room relay-assigned")

        if scenario.join_first:
            joiner = start_bot(args.godot, relay_port, scenario, "joiner", env, out_dir)
            if not wait_until(lambda: joiner.has_event("ONLINE_BOT_WAITING"), 15.0):
                result["failures"].append("joiner did not observe the missing room before CREATE")
            creator = start_bot(args.godot, relay_port, scenario, "creator", env, out_dir)
        else:
            creator = start_bot(args.godot, relay_port, scenario, "creator", env, out_dir)
            time.sleep(START_GAP)
            joiner = start_bot(args.godot, relay_port, scenario, "joiner", env, out_dir)

        deadline = time.monotonic() + args.timeout
        last_report = 0.0
        while time.monotonic() < deadline:
            if relay.poll() is not None:
                result["failures"].append("relay exited during the scenario")
                break
            if scenario.once:
                if creator.poll() is not None and joiner.poll() is not None:
                    break
            else:
                creator_finishes = len(creator.events("ONLINE_BOT_MATCH_FINISHED"))
                joiner_finishes = len(joiner.events("ONLINE_BOT_MATCH_FINISHED"))
                if creator_finishes >= scenario.matches and joiner_finishes >= scenario.matches:
                    break
            now = time.monotonic()
            if now - last_report >= 10.0:
                last_report = now
                print(f"  ... {now - started:.0f}s "
                      f"creator={len(creator.events('ONLINE_BOT_SCORE'))} points, "
                      f"joiner={len(joiner.events('ONLINE_BOT_SCORE'))} points")
            time.sleep(0.05)
        else:
            result["failures"].append(f"timed out after {args.timeout:.0f}s")

        if not scenario.once:
            creator.stop()
            joiner.stop()
        else:
            for process in (creator, joiner):
                if process.poll() is None:
                    process.stop()

        # Let pump threads append the last lines and flush JSON events.
        time.sleep(0.2)
        result["failures"].extend(validate_common(scenario, creator, joiner, relay))
        result["failures"].extend(validate_scores(scenario, creator, joiner))
        result["failures"].extend(validate_reconnect(scenario, creator, joiner))
        visual_failures, visual_metrics = validate_visual(scenario, creator, joiner)
        result["failures"].extend(visual_failures)
        result["visual_metrics"] = visual_metrics
        voice_failures, voice_metrics = validate_voice(scenario, creator, joiner)
        result["failures"].extend(voice_failures)
        result["voice_metrics"] = voice_metrics

        for process in (creator, joiner):
            if process is None:
                continue
            result[f"{process.result.name}_events"] = {
                "match_started": len(process.events("ONLINE_BOT_MATCH_STARTED")),
                "match_restarted": len(process.events("ONLINE_BOT_MATCH_RESTARTED")),
                "match_finished": len(process.events("ONLINE_BOT_MATCH_FINISHED")),
                "scores": len(process.events("ONLINE_BOT_SCORE")),
                "rematch_ready": len(process.events("ONLINE_BOT_REMATCH_READY")),
                "waiting": len(process.events("ONLINE_BOT_WAITING")),
                "reconnecting": len(process.events("ONLINE_BOT_RECONNECTING")),
                "reconnected": len(process.events("ONLINE_BOT_RECONNECTED")),
                "peer_disconnected": len(process.events("ONLINE_BOT_PEER_DISCONNECTED")),
                "outage_scheduled": len(process.events("ONLINE_BOT_OUTAGE_SCHEDULED")),
            }
            summaries = process.events("ONLINE_BOT_SUMMARY")
            if summaries:
                result[f"{process.result.name}_summary"] = summaries[-1]
            result["notes"].append(
                f"{process.result.name} exit={process.result.returncode} "
                f"log={process.result.log_path}"
            )
        result["relay_events"] = {
            "ready": len(relay.events("RELAY_SERVER_READY")),
            "errors": len(relay.events("RELAY_ERROR")),
        }
        result["status"] = "PASS" if not result["failures"] else "FAIL"
        result["duration_s"] = round(time.monotonic() - started, 2)
        if result["failures"]:
            print("  FAIL: " + " | ".join(result["failures"]))
            for process in (creator, joiner):
                if process is not None:
                    print(f"  --- {process.result.name} events ---")
                    print(compact_process_lines(process.lines_snapshot()))
        else:
            print(f"  PASS in {result['duration_s']:.1f}s")
        return result
    except Exception as error:  # noqa: BLE001 - report every harness failure
        result["failures"].append(f"harness exception: {error}")
        result["duration_s"] = round(time.monotonic() - started, 2)
        print(f"  FAIL: {error}")
        return result
    finally:
        for process in (creator, joiner, relay):
            if process is not None:
                if process.poll() is None:
                    process.stop()
                process.close_log()
        write_summary(args.out_dir, [result])


def write_summary(out_dir: Path, results: list[dict]) -> None:
    out_dir.mkdir(parents=True, exist_ok=True)
    summary_path = out_dir / "summary.json"
    existing = []
    if summary_path.exists():
        try:
            existing = json.loads(summary_path.read_text())
        except json.JSONDecodeError:
            existing = []
    by_name = {entry["scenario"]: entry for entry in existing}
    for entry in results:
        by_name[entry["scenario"]] = entry
    ordered = [by_name[name] for name in SCENARIO_ORDER if name in by_name]
    summary_path.write_text(json.dumps(ordered, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    lines = [
        "# Two-bot online E2E",
        "",
        "Real Node.js relay + two separate Godot bot processes over UDP.",
        "",
        "| scenario | network | status | duration | points (C/J) | reconnect |",
        "| --- | --- | --- | ---: | ---: | --- |",
    ]
    for entry in ordered:
        creator_events = entry.get("creator_events", {})
        joiner_events = entry.get("joiner_events", {})
        reconnect = (creator_events.get("reconnected", 0) + joiner_events.get("reconnected", 0))
        lines.append(
            f"| {entry['scenario']} | {entry.get('creator_profile', '')} / "
            f"{entry.get('joiner_profile', '')} | {entry['status']} | "
            f"{entry.get('duration_s', 0):.1f}s | "
            f"{creator_events.get('scores', 0)}/{joiner_events.get('scores', 0)} | "
            f"{reconnect} |"
        )
    lines.append("")
    for entry in ordered:
        lines.append(f"## {entry['scenario']}")
        lines.append("")
        lines.append(entry.get("description", ""))
        if entry.get("failures"):
            lines.append("")
            lines.append("Failures:")
            for failure in entry["failures"]:
                lines.append(f"- {failure}")
        lines.append("")
    (out_dir / "summary.md").write_text("\n".join(lines), encoding="utf-8")


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--godot", default=os.environ.get("GODOT", "godot"))
    parser.add_argument("--node", default=os.environ.get("NODE", "node"))
    parser.add_argument("--scenario", action="append", choices=[s.name for s in SCENARIOS],
                        help="run only the named scenario (repeatable)")
    parser.add_argument("--timeout", type=float, default=DEFAULT_TIMEOUT,
                        help="per-scenario wall-clock timeout")
    parser.add_argument("--out", type=Path, default=None,
                        help="result directory (default tests/results/e2e-two-bot/<timestamp>)")
    args = parser.parse_args()

    if not RELAY_SCRIPT.exists():
        print(f"relay build missing: {RELAY_SCRIPT}; run `cd relay && npm run build`", file=sys.stderr)
        return 2
    args.out_dir = args.out or (RESULT_ROOT / time.strftime("%Y%m%d-%H%M%S"))
    args.out_dir.mkdir(parents=True, exist_ok=True)

    env = os.environ.copy()
    env.setdefault("XDG_CONFIG_HOME", str(ROOT / ".godot_localappdata"))
    env.setdefault("XDG_DATA_HOME", str(ROOT / ".godot_appdata"))
    # Bots are debug-build Godot processes; keep their high-volume online
    # diagnostics off but leave ONLINE_BOT_* lifecycle JSON on stdout.
    env["PINGPONG_ONLINE_DIAG"] = "0"
    env["PINGPONG_BOT_STATUS"] = "1"
    env["PINGPONG_BOT_VISUAL_PROBE"] = "1"

    selected_names = args.scenario or [scenario.name for scenario in SCENARIOS]
    selected = [scenario for scenario in SCENARIOS if scenario.name in selected_names]
    print(f"GODOT={args.godot}")
    print(f"RELAY={RELAY_SCRIPT}")
    print(f"OUT={args.out_dir}")

    results = [run_scenario(scenario, args, env) for scenario in selected]
    failures = [entry for entry in results if entry["status"] != "PASS"]
    print("\n=== E2E SUMMARY ===")
    for entry in results:
        print(f"{entry['status']:4} {entry['scenario']:<20} {entry['duration_s']:6.1f}s "
              f"{entry.get('creator_profile', '')} | {entry.get('joiner_profile', '')}")
        for failure in entry.get("failures", []):
            print(f"     - {failure}")
    print(f"Results: {args.out_dir}")
    print(f"{len(results) - len(failures)}/{len(results)} scenarios passed")
    return 0 if not failures else 1


if __name__ == "__main__":
    sys.exit(main())
