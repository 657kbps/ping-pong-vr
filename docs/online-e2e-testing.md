# Online Two-Bot End-to-End Testing Guide

This guide documents the architecture, usage, fault-injection model, and troubleshooting notes for [tests/online_two_bot_e2e.py](../tests/online_two_bot_e2e.py). Whenever modifying online protocols, relay match logic, authority handoff, scoring, post-match menus, voice, or disconnect handling, run this two-process E2E harness in addition to the single-process Godot online suites.

Related documentation:

- [Multiplayer Guide](multiplayer.md): Relay deployment, client configuration, and bot CLI flags
- [Multiplayer Architecture](multiplayer-design.md): Protocol, ball ownership, reconnect, and voice design
- [Testing & Diagnostics](../tests/README.md): Complete Godot/Python test matrix

## 1. Purpose & Scope

Single-process Godot suites (`online_test`, `online_main_test`) run two sessions inside one engine process. While fast for logic regressions, they cannot exercise:

- A standalone Node.js relay process with real OS UDP sockets and packet ordering;
- Two independent Godot processes with separate clocks, frame pacing, timeouts, and reconnect loops;
- Wall-clock relay timers interacting with simulated client physics;
- Process startup races, join retries, disconnect grace-window expiry, and rematch sequencing;
- Real packet jitter, loss, and duplication effects on PingBall and compressed voice queues.

Two-process E2E covers all of these boundaries (though it does not replace on-device dual-headset VR playtesting).

## 2. Architecture

```text
creator bot (Godot) ── UDP proxy ──┐
                                   ├── Node.js relay ── UDP ── Real rooms / scoring / reconnect
joiner bot  (Godot) ── UDP proxy ──┘
        │
        └── $PINGPONG_BOT_* JSON telemetry ── Python harness assertions
```

| Component | Role |
| --- | --- |
| [relay/src](../relay/src) / `relay/dist/server.js` | Production UDP relay: room allocation, `MatchAuthority`, phase timers, reconnect tokens |
| [scenes/online_bot.tscn](../scenes/online_bot.tscn) | Independent bot processes running real `AIPlayer`, Rust ball/net, and `OnlineBotClient` |
| [scripts/online/online_latency_proxy.gd](../scripts/online/online_latency_proxy.gd) | In-process bidirectional UDP proxy injecting latency, jitter, loss, duplicates, and outages |
| [scripts/online/online_bot_main.gd](../scripts/online/online_bot_main.gd) | Bot CLI parsing, visual/voice telemetry emission, and exit status |
| [tests/online_two_bot_e2e.py](../tests/online_two_bot_e2e.py) | Orchestrates relay and bots, parses JSON telemetry, asserts invariants, writes reports |

The harness never mutates game state directly; all assertions derive from emitted JSON events and relay stdout logs.

## 3. Quick Start

Prerequisites: imported Godot assets, `godot` and `node` on `PATH`, and a built `relay/dist/server.js`.

```sh
cd relay && npm ci && npm run build && cd ..
python3 tests/online_two_bot_e2e.py
```

Run selected scenarios or custom binaries:

```sh
python3 tests/online_two_bot_e2e.py --scenario latency_jitter
python3 tests/online_two_bot_e2e.py --scenario visual_state --scenario voice_audio
python3 tests/online_two_bot_e2e.py --scenario outage_reconnect --scenario rematch
python3 tests/online_two_bot_e2e.py --timeout 300 --godot /path/to/godot --node /path/to/node
```

Artifacts are written to `tests/results/e2e-two-bot/<timestamp>/`:

- `summary.md` and `summary.json`: Pass/fail status, failure reasons, and visual/voice metrics
- `<scenario>-creator.log`, `<scenario>-joiner.log`, `<scenario>-relay.log`: Full process logs including `ONLINE_BOT_VISUAL`, `ONLINE_BOT_STATUS`, and `ONLINE_BOT_VOICE_SUMMARY`

## 4. Scenario Matrix

| Scenario | Network Conditions | Verification Focus |
| --- | --- | --- |
| `clean` | Ideal network | Fixed-step control group with full two-sided AI rallies |
| `latency_jitter` | Bidirectional RTT + jitter/reordering | Paddle/ball/PingBall latency tolerance |
| `loss_duplicate` | 4% loss, 2% duplicates, jitter | Reliable retransmission and snapshot resilience |
| `loss_heavy` | 12% loss, 3% duplicates, jitter | Sustained degraded network, reordering, reliable window |
| `outage_reconnect` | Full outage for several seconds | Client silence timeout, token reconnect, `PAUSED` recovery |
| `outage_expired` | Outage exceeding 45 s grace period | Failed peer exit, `FORFEIT` victory, no false rematch |
| `join_race` | Joiner starts before creator | Room-not-found retries and handshake resilience |
| `latency_extreme` | Asymmetric ~300 ms RTT | High-latency `HIT`, snapshots, and PingBall path |
| `rematch` | Ideal network | Mutual `READY` rematch in same room across two full matches |
| `visual_state` | Ideal network | Ball mesh/alpha/bounds, paddle poses, cross-process mirroring |
| `voice_audio` | 80 ms RTT, 4% loss, 2% duplicates, jitter | Synthetic 440 Hz PCM via `OnlineVoice` ADPCM/FEC and jitter buffer |

Fault scenarios pass `--idle-returns` to the weaker bot (serves normally without returning opponent shots) so matches complete within bounded wall time, while `clean` preserves full two-sided AI rallies.

## 5. Network Fault Injection

`OnlineLatencyProxy` injects impairments per direction inside the bot process (excluded from production game builds):

- `--latency-ms`: Split evenly across outbound/inbound paths (both bots proxied stack latencies).
- `--jitter-ms`: Per-packet random jitter (capable of reordering even with zero base latency).
- `--loss-percent` / `--duplicate-percent`: Applied at `_enqueue()`.
- `--outage-after-start-ms` / `--outage-ms`: Drops queued and incoming packets to simulate a Wi-Fi freeze (must exceed the 4 s client timeout and 3 s server heartbeat timeout to test reconnect, or exceed 45 s to test grace-window expiry).

## 6. Telemetry & Assertions

### 6.1 Lifecycle Invariants

Harness checks `ONLINE_BOT_MATCH_STARTED`, `ONLINE_BOT_MATCH_RESTARTED`, `ONLINE_BOT_SCORE`, `ONLINE_BOT_MATCH_FINISHED`, `ONLINE_BOT_REMATCH_READY`, `ONLINE_BOT_RECONNECTING`, `ONLINE_BOT_RECONNECTED`, `ONLINE_BOT_PEER_DISCONNECTED`, `ONLINE_BOT_RELAY_ERROR`, and `ONLINE_BOT_SUMMARY`:

- Exact start/finish counts matching scenario targets;
- Matching final scores/games across both bots with complementary winners;
- Monotonic scores within each match (resets permitted only on `rematch`);
- Zero unexpected reconnects/disconnects in clean/loss scenarios; expected recovery events in outage scenarios;
- Expected exit codes (`0` for normal completion; non-zero permitted/required for expired-outage loser).
- Post-`GAME_OVER` `PEER_LEFT` from a `--once` peer tearing down immediately is ignored after the deciding point.

### 6.2 Visual Probes

Bots log `ONLINE_BOT_VISUAL` every 100 ms, checking:

- Visible balls have visible meshes and normal alpha (never root-visible with hidden mesh);
- Live balls during `RALLY`/`WAITING_SERVE` stay within court bounds and remain in motion (`POINT`/`GAME_OVER` balls may fall beyond the table because bot worlds omit arena walls/floor);
- Local paddles remain on the local side and remote proxies receive real poses on the opponent side;
- `visual_state` aligns processes via **Unix wall clock** (`Time.get_unix_time_from_system()`, never process-relative `Time.get_ticks_msec()`) to assert cross-process paddle mirroring and serve-anchor alignment.

### 6.3 Synthetic Voice Verification

`voice_audio` exercises the production `OnlineVoice` ADPCM/FEC pipeline (`send_test_pcm(440 Hz)` → relay → `_on_voice_received()` → jitter buffer) and validates packet counts, queue bounds, underruns, and decoded SNR via `validate_voice()` in `online_two_bot_e2e.py`. Headless bots have no `AudioServer` speaker hardware, so acoustic echo cancellation and headphone timbre still require on-device testing.

## 7. Common Pitfalls

1. **Stale `relay/dist/server.js`**: Always run `cd relay && npm run build` after editing `relay/src/`.
2. **Process-relative timestamps**: Always use `Time.get_unix_time_from_system()` for cross-process comparisons.
3. **Unthrottled `--fixed-fps`**: Accelerates headless simulation faster than wall clock; use `--bot-fps=90` for network-timed scenarios.
4. **Diagnostic log noise**: Harness sets `PINGPONG_ONLINE_DIAG=0` by default; enable `1` or `--debug-log` only when debugging failures.
5. **Parallel execution**: Two bots + relay consume multiple CPU cores; run `online_two_bot_e2e.py` serially, never concurrently with `run_tests.py`.
6. **Hardcoded relay ports**: Always use `--port=0` per scenario so parallel/repeated runs never collide.

## 8. Post-Change Checklist

1. Verify relay build and unit suite: `cd relay && npm run verify`
2. Run Godot online and menu suites:
   ```sh
   python3 tests/run_tests.py --fps 90 \
     --suite online_test --suite online_main_test \
     --suite online_physics_test --suite online_fault_test \
     --suite online_bot_test --suite menu_flow_test
   ```
3. Run two-process E2E: `python3 tests/online_two_bot_e2e.py`
4. Inspect the current run's `summary.md` and `summary.json` (never cite historical logs).
5. Perform final hardware verification on two headsets for haptics, tracking latency, audio, and sustained frame rate.
