# Online Multiplayer Guide

Online multiplayer connects two players via a **plaintext UDP relay** with **server-authoritative scoring** and **receiver-local ball authority**. The relay service is implemented in **TypeScript** ([relay/src](../relay/src), compiled to `relay/dist/`) running on **Node.js 24** with zero runtime dependencies and no TLS/certificate setup.

Clients and relay communicate using protocol **PPV3**; legacy PPV2 packets are rejected. The relay manages rooms, scores, serve rotation, disconnect grace windows, and match phases, while clients handle local paddle and ball physics simulation.

> **Security Notice**: Traffic is unencrypted and unauthenticated. Anyone who can reach the relay UDP port can read, spoof, or tamper with room traffic, including scores and ball authority. Expose the relay port only on trusted networks (LAN or private VPN), never on untrusted public networks.

## Gameplay & Menu Flow

The flat VR menu is structured into a top-level mode page, single-player setup page, online page (`Create Room` / `Join Room` tabs), and post-match online result page:

- **Mode Page**: `Single Player` / `Online Match` / `Quit`.
- **Online Match → Create Room**: Configure Match Format, Paddle Hand, optional Room Password (blank by default), `PingBall`, and `Voice`, then select `Create Room`. Four-digit room codes are assigned automatically by the relay.
- **Online Match → Join Room**: Displays active rooms from the relay (password-protected rooms show a lock icon and prompt via the system virtual keyboard modal). The list refreshes every 2 seconds or on `Refresh`.
- **Post-Match Result Page**: Pressing Pause after `GAME_OVER` opens `Rematch` / `Leave Room` without tearing down the room; only `Leave Room` closes the session and returns to the online setup page.

### Two-Device Session Flow

1. Player A opens **Create Room**, sets an optional password, and confirms; the relay assigns a 4-digit room code displayed on the HUD.
2. Player B opens **Join Room**, selects the room from the list, and enters the password if required.
3. Once both clients send `READY`, the server begins play. The room creator serves first, alternating every 2 points (and every point from 10:10 deuce).
4. After `GAME_OVER`, if both players select `Rematch`, the server starts a fresh match inside the same room; if only one confirms, the session waits safely without prematurely restarting.

## Running the Relay Server (Node.js)

Requires **Node.js 24** (pinned in `.nvmrc` and `relay/package.json`). Godot is not required on the relay host. Run on a host reachable over UDP by both headsets:

```sh
cd relay && npm ci && npm run build
node dist/server.js --port=31234 --bind=0.0.0.0
```

### Building a Standalone Single-File Relay Executable

Release packaging can bundle the relay into a standalone native binary using Node.js 24 SEA (Single Executable Application), requiring no Node installation on the target server:

```sh
cd relay && npm ci
npm run build:sea
# Output: ../dist/pingpong-relay-linux-x64 (validated on Linux x64)
```

Launch the standalone binary:

```sh
./dist/pingpong-relay-linux-x64 --port=31234 --bind=0.0.0.0
```

Startup logs JSON readiness markers (`port=0` selects an ephemeral OS port):

```text
RELAY_SERVER_READY {"bind":"0.0.0.0","port":31234,"tls":"none"}
```

| CLI Flag | Default | Description |
| --- | --- | --- |
| `--port=` | `31234` | UDP listening port (`0` for OS-assigned ephemeral port) |
| `--bind=` | `0.0.0.0` | Bind IP address |
| `--parent-pid=` | *(none)* | Watch parent PID (used by `--with-relay` bot child mode) |

The relay is event-driven with zero idle polling: when no rooms or clients are active, no timers are armed (unless `--parent-pid=` is passed). Open **UDP 31234** (not TCP) in host firewalls/security groups. After modifying `relay/src/`, run `cd relay && npm run verify` (`tsc --noEmit` + `biome check` + `npm test`).

### Deploying with systemd (Linux)

```sh
sudo useradd --system --home-dir /var/lib/pingpong-relay --create-home --shell /usr/sbin/nologin pingpong
sudo chown -R pingpong:pingpong /opt/ping-pong-vr /var/lib/pingpong-relay

# Source deployment (Node.js running dist/server.js)
sudo cp /opt/ping-pong-vr/tools/systemd/pingpong-relay.service /etc/systemd/system/
# Or standalone binary deployment (pingpong-relay-linux-x64)
sudo cp /opt/ping-pong-vr/tools/systemd/pingpong-relay-single.service /etc/systemd/system/pingpong-relay.service

sudo systemctl daemon-reload
sudo systemctl enable --now pingpong-relay
sudo journalctl -u pingpong-relay -f

# Open UDP port (ufw / firewalld)
sudo ufw allow 31234/udp
# or: sudo firewall-cmd --permanent --add-port=31234/udp && sudo firewall-cmd --reload
```

## Client Configuration

Clients require only the relay endpoint (default `49.235.191.8:31234` UDP). Precedence from highest to lowest:

1. CLI flag: `--relay=HOST:PORT` (or `--config=/path/online.json`)
2. Environment variable: `PINGPONG_RELAY`
3. Config file: `user://online.json`, plus `/sdcard/Android/data/<package>/files/online.json` on Android/PICO (`com.miragevr.tt` or `com.miragevr.debug_tt`)

Example `online.json`:

```json
{
  "relay": "49.235.191.8:31234",
  "voice": true,
  "pingball": 0
}
```

- `pingball`: `0 = Auto`, `1 = On`, `2 = Off`. `voice`: boolean.
- On PICO headsets connected via ADB, push `online.json` to both release and diagnostics directories in one step:
  ```sh
  python3 tools/deploy_pico_online.py --relay 49.235.191.8:31234
  ```

## Single-Headset Practice with the Headless Bot

When testing with a single VR headset, run [scenes/online_bot.tscn](../scenes/online_bot.tscn) on a host computer. It drives the six-tier `AIPlayer`, Rust `PingPongBall`/`SoftNet`, and `OnlineSession` over full PPV3:

```sh
# Launch relay + headless AI opponent in one command
godot --headless --xr-mode off --path . \
  --scene res://scenes/online_bot.tscn -- \
  --with-relay --bind=0.0.0.0 --port=31234 \
  --create --difficulty=4 --wins=1
```

`--with-relay` spawns `node relay/dist/server.js` (overridable via `PINGPONG_NODE`) with `--parent-pid` supervision and checks for port conflicts before binding. Configure the headset with your host's LAN IP (`python3 tools/deploy_pico_online.py --relay 192.168.1.10:31234`) and join the bot's room from **Online Match → Join Room**.

To attach to an already-running external relay:

```sh
node relay/dist/server.js --port=31234 --bind=0.0.0.0 &
godot --headless --xr-mode off --path . \
  --scene res://scenes/online_bot.tscn -- \
  --relay=127.0.0.1:31234 --create --password=2468 --difficulty=5
```

| Bot Flag | Description |
| --- | --- |
| `--with-relay` | Spawn a supervised Node.js relay subprocess (with `--bind=`, `--port=`) |
| `--relay=HOST:PORT` | Connect to an existing relay (or `--config=/path/online.json`) |
| `--create` / `--join` | Create a room (default) or join via room list discovery |
| `--room=1234` | Target room code when using `--join` (ignored in `--create`) |
| `--password=...` | Optional room password |
| `--difficulty=1..6` | AI tier (`1=Beginner` .. `6=Unbeatable`) |
| `--wins=1\|3\|4` | Match format when creating a room |
| `--latency-ms=0..5000` | Simulated round-trip latency via in-process UDP proxy (half per direction; keep ≤ ~2000 ms for 3 s heartbeat timeout) |
| `--jitter-ms=0..1000` | Random per-packet jitter layered onto proxy latency |
| `--once` | Exit after one match instead of recycling the room continuously |
| `--debug-log` | Emit `BOT_DIAG` telemetry to `user://online_bot_diag.log` |

### Online Diagnostic Logging

Pass `--debug-log` to the headless bot or inspect diagnostics APK logs at `/sdcard/Android/data/com.miragevr.debug_tt/files/debug_logs/<session>.log`. Tag prefixes distinguish subsystems: `SESSION_*` (handshake, reconnect, RTT, ball packet counters `SESSION_BALL_TX`/`RX`), `ONLINE_*` (phases, serve, PingBall), `VOICE_*` (mic permissions, RMS, queue, drops), `REMOTE_*` (remote paddle intervals and interpolation error), `PINGBALL_*`, `MENU_*`, `AUDIO_*`, and `NET_*`.

## Network Model Summary

- **Transport**: Plaintext UDP binding room/slot by source IP:port (capped at 8,192 tracked sources); NAT rebinding uses reconnect tokens.
- **Handshake & Lobby**: `CREATE` (15-byte header, no room field) lets the relay allocate a 4-digit room; `JOIN` and `LIST`/`ROOM_LIST` support discovery and optional plaintext room passwords.
- **Paddle Sync**: 90 Hz local pose, linear velocity, and angular velocity; remote paddles are visual-only (excluded from local ball physics) with 3-packet window (33.3 ms) interpolation and brief linear extrapolation.
- **Serve Ball Stream**: During `WAITING_SERVE`, the server streams 90 Hz `BALL` snapshots of the held/tossed ball so the receiver renders the ball at the real hand anchor.
- **PingBall Compensation**: Renders the delayed authoritative ball in the same opaque color while fading the hitter's immediate prediction ball to 0% alpha over 0.3 s; snaps main ball opacity back to 100% immediately upon opponent return, `POINT`, `GAME_OVER`, pause, or empty PingBall buffers.
- **Voice Chat**: 16 kHz mono, 20 ms frames compressed 4:1 via IMA ADPCM (163 B/frame) plus previous-frame FEC (~16 KB/s total), with adaptive 60–200 ms jitter buffering, 20 ms fade-out PLC for burst loss, 90 Hz high-pass filtering, and soft compression.
- **Ball Authority & Checkpoints**: After local paddle contact, the hitter sends `HIT` and transfers authority to the receiver, which runs Rust `BallKernel` and reports table/net/out events while streaming 15 Hz `BallCheckpoint` correction snapshots.
- **Reliable Channels**: Bidirectional reliable sequence streams (256-packet window, 120 ms retransmit, 8 s unacked reconnect trigger) terminate at the relay.
- **Coordinate Mirroring**: Both clients play from `-X`; incoming peer transforms rotate 180° around `+Y`.

## Disconnect & Reconnect

- Clients send 1 Hz `PING` heartbeats. If the relay receives no packets from a slot for **3 heartbeats (3 seconds)**, it transitions the match to `PAUSED`, notifies the peer, and holds the slot/token for **45 seconds**.
- Clients trigger local auto-reconnect after **4 seconds** of silence, pausing local ball simulation and PingBall immediately and retrying `RECONNECT` every 500 ms without extending the 45 s server deadline.
- When both players return `READY`, the server resumes from `WELCOME` and restarts the interrupted rally at serve without point penalty.
- Exceeding the 45 s grace period awards a `FORFEIT` win in active matches (or returns cleanly to lobby if still in `WAITING`/`WELCOME`).

## Automated Tests

```sh
# Headless Godot online regression suites (90 FPS pacing)
python3 tests/run_tests.py --fps 90 --suite online_test --suite online_main_test \
  --suite online_physics_test --suite online_fault_test --suite online_bot_test

# Two-process E2E verification (real Node.js relay + two Godot bot processes)
python3 tests/online_two_bot_e2e.py
python3 tests/online_two_bot_e2e.py --scenario outage_reconnect --scenario rematch

# Node.js relay protocol interoperability test
python3 tests/relay_node_test.py
```

See [Online Two-Bot E2E Testing](online-e2e-testing.md) and [Testing & Diagnostics](../tests/README.md) for scenario details and troubleshooting.

## Known Limitations

- **No encryption or authentication**: Plaintext UDP is vulnerable to eavesdropping, spoofing, and cheating; room passwords gate lobby entry only.
- **No matchmaking, friends, Elo, or spectating**: Room discovery is lobby list only.
- **Voice codec**: Uses IMA ADPCM + FEC + PLC without Opus or acoustic echo cancellation (AEC); headset wearers should use headphones.
- **Relay-only topology**: No P2P hole-punching or TURN fallback; single-region deployment.
- **One match configuration per room**: `GAME_OVER` rooms allow mutual rematches between the same two players; switching opponents requires creating a new room.
