# Multiplayer Architecture & Design Boundaries

This document outlines the architectural rationale, receiver-local ball authority model, latency compensation, and implemented multiplayer modules. Operational workflows and limits are documented in [Multiplayer Guide](multiplayer.md).

## 0. Executive Summary

Ping Pong VR adopts a **"Regional Relay + Lightweight Authority"** architecture rather than running 180 Hz ball physics on a central server:

- **Relay Server (Transport & Room Control)**: Manages rooms, clocks, packet forwarding, and disconnect grace windows.
- **Lightweight Server Authority (Match Rules)**: Owns serve turns, point/game scores, pauses, forfeits, and match phases without per-frame physics stepping.
- **Receiver-Local Ball Authority**: Whichever player is receiving the ball simulates it locally using the Rust `BallKernel`. The hitter experiences zero-RTT local paddle contact and transfers post-contact `BallState` via `HitEvent`.
- **Custom Binary UDP Protocol (PPV3)**: Streams 90 Hz paddle poses, 15 Hz ball checkpoints, and reliable hit/bounce/score events instead of `MultiplayerSynchronizer`.

**Core principle**: The server decides *how the point is scored*; the local client decides *how your paddle strikes the ball*—never let a server round-trip dictate contact feel.

## 1. Reference Research (Eleven Table Tennis Public Findings)

Observed behaviors documented in community wikis and developer posts informed this design:

- **P2P-first with global relay fallback** works well long-term, though relay-only is ideal for initial bring-up (adding only single-digit to low-tens of milliseconds for regional peers).
- **Jitter matters more than raw ping**: A steady moderate ping plays cleaner than a low but jittery ping.
- **PingBall latency compensation**: Spawning/displaying a delayed authoritative copy of the ball aligned with peer RTT ensures the opponent's paddle contacts the ball accurately rather than hitting empty air after a local double-bounce.

## 2. Architecture Comparison

| Approach | Hit Feel | Server Cost | Anti-Cheat | Complexity | Target Stage |
| --- | --- | --- | --- | --- | --- |
| P2P Direct | Best (shortest path) | Minimal | Weak (client trust) | High (STUN/NAT/fallback) | Future phase |
| Pure UDP Relay | Good (+relay hop) | Bandwidth/forwarding | Very weak | Low–Medium | Initial bring-up |
| **Relay + Lightweight Authority** | **Good** | **Low (state machine + relay)** | **Medium (rule validation)** | **Medium** | **Implemented** |
| Full Server-Authoritative Physics | Poor without complex rollback | High (180 Hz per match) | Strong | Very high | Not recommended for v1 |

Because table tennis contacts depend on sub-millisecond blade position, orientation, and angular velocity, server-side hit detection creates frequent disagreements and jarring visual rollbacks. Receiver-local contact authority avoids this entirely.

## 3. Target Architecture

```text
                        ┌──────────────────────────────┐
                        │ Lobby / Matchmaking / Auth   │  (Future HTTPS + WSS)
                        └──────────────┬───────────────┘
                                       │ room token, relay address
                                       │
┌──────────────────┐    UDP    ┌───────▼────────┐    UDP    ┌──────────────────┐
│ PICO / PC Client │◄─────────►│  Regional      │◄─────────►│ PICO / PC Client │
│ A                │           │  UDP Relay     │           │ B                │
└──────────────────┘           └───────┬────────┘           └──────────────────┘
                                       │ optional (future)
                               ┌───────▼────────┐
                               │ Shadow Referee │
                               │ pingpong_core  │
                               └────────────────┘
```

- **Why UDP**: At 90 Hz (~11.11 ms/frame), TCP head-of-line blocking stalls fresh state behind a single lost packet. UDP lets pose/ball snapshots supersede stale packets while running lightweight selective reliability only for discrete events (`HIT`, `EVENT`, `READY`, `MATCH`).

## 4. Ball Ownership Model: Receiver Authority

### 4.1 Ownership Handoff

At any instant during live play, exactly one client holds ball authority:

- `LOCAL_AUTHORITY`: Simulates the incoming ball segment, detects paddle hit, table bounces, net contacts, and out-of-bounds faults.
- `REMOTE_AUTHORITY`: Displays immediate local prediction after hitting while waiting for `HIT_ACK`, `BallCheckpoint`, PingBall frames, or authoritative `POINT`/`MATCH` updates.

Flow:
1. Before serve, the server client holds ball authority.
2. On serve contact, the server records post-contact `position`, `velocity`, `spin`, and `sim_time`, sends `HIT`, and yields authority to the receiver.
3. The receiver resets its Rust `BallKernel` segment to that state and simulates locally; its paddle contact or miss events become authoritative.
4. On return contact, the receiver sends `HIT` and hands authority back.

### 4.2 Prediction Ball vs. PingBall

- **Main Prediction Ball**: Appears immediately on local contact for instant visual, audio, trail, and haptic response.
- **PingBall (Authoritative Delayed Copy)**: Rendered once `HIT_ACK` / peer snapshots arrive at peer RTT offset; the main prediction ball fades out over 0.3 s while PingBall remains opaque, snapping cleanly back to the main ball upon opponent return, `POINT`, or `GAME_OVER`.

### 4.3 Paddle & Ball State Sync

- Local paddles step at 180 Hz and transmit 90 Hz snapshots (`pose`, `linear_velocity`, `angular_velocity`). Remote paddles remain visual-only with zero local physics colliders, using 3-packet window interpolation (`33.3 ms`) and short-window linear extrapolation.
- Players use stable slots (`0` / `1`), never transient Godot `get_instance_id()` values.
- `BallKernel` exposes `reset_for_segment` / `get_network_state` without re-instantiating native objects between shots.

## 5. Match Rules & Serve Synchronization

`MatchAuthority` (`relay/src/match.ts`) maintains `phase`, `server_slot`, `scores[2]`, `games[2]`, `games_to_win`, `rally_id`, and `stroke_seq`, validating serve legality, double-bounces, let serves, and 25-second rally stall protection before broadcasting `MATCH` snapshots. During `WAITING_SERVE`, the server streams held/tossed ball positions at 90 Hz so the receiver displays the ball at the true hand/toss anchor.

## 6. Design Guardrails (Anti-Patterns Avoided)

- Do **not** use `MultiplayerSynchronizer` for high-frequency VR ball/paddle state.
- Do **not** let remote paddles collide with the locally simulated ball.
- Do **not** RPC `MatchController` state directly between peers without server arbitration.
- Do **not** stream real-time ball state over TCP/WebSockets.

## 7. Server Implementation & Future Scaling

The production relay (`relay/src/`, Node.js 24 TypeScript) serves both live play and headless regression suites (`tests/test_relay.gd`, `tests/online_two_bot_e2e.py`) so there is only one authoritative rule implementation. Future scaling toward ranked competitive play can introduce:
- Multi-region relay deployment (selection by `rtt + 2 * jitter`)
- Shadow Referee verification replaying `HitEvent` payloads through `pingpong_core::ball::BallKernel` (checking speed ≤ 42 m/s, spin ≤ 900 rad/s, and trajectory consistency)
- Encrypted datagrams (DTLS 1.3 / QUIC datagrams) and short-lived HTTPS-issued session tokens

## 8. Roadmap Milestones

- **M0 (LAN / Single-Region Relay)**: 1v1 UDP relay, paddle sync, hit/authority handoff, PingBall validation under simulated RTT/jitter. *(Implemented)*
- **M1 (Playable Rooms & Recovery)**: Room creation/listing, optional password, authoritative scoring/serve rotation, 45 s disconnect grace window, token reconnect, ADPCM/FEC voice. *(Implemented)*
- **M2 (Competitive & Global Scale)**: Matchmaking, Elo, Shadow Referee anti-cheat, P2P hole-punching with relay fallback, spectator mode, and AEC/Opus voice evaluation. *(Future)*

## 9. Implemented Modules Reference

- [scripts/online/online_protocol.gd](../scripts/online/online_protocol.gd): PPV3 15-byte `CREATE` / 17-byte standard headers, binary serialization, message types, and shared `Phase`/`Reason` enums.
- [scripts/online/online_session.gd](../scripts/online/online_session.gd): UDP socket lifecycle, handshake retries, heartbeats, RTT/jitter tracking, and reconnect state machine.
- [scripts/online/online_reliable_channel.gd](../scripts/online/online_reliable_channel.gd): Shared bidirectional reliable ordered delivery (256-packet window, 120 ms retransmit, 8 s timeout).
- [scripts/online/online_match.gd](../scripts/online/online_match.gd): Authority handoff, serve anchor streaming, 15 Hz checkpoint reconciliation, localized NetNotice integration, and post-match rematch flow.
- [scripts/online/online_security.gd](../scripts/online/online_security.gd): Relay endpoint parsing and `online.json` / CLI / env resolution.
- [scripts/online/online_voice.gd](../scripts/online/online_voice.gd) & [scripts/online/ping_ball_view.gd](../scripts/online/ping_ball_view.gd): IMA ADPCM/FEC voice pipeline and PingBall delayed ball view.
- [scripts/online/online_latency_proxy.gd](../scripts/online/online_latency_proxy.gd): In-process UDP fault/latency proxy used by headless bot testing.
- [scripts/online/remote_opponent.gd](../scripts/online/remote_opponent.gd): Visual-only remote paddle proxy with 3-packet window interpolation.
- [scripts/main.gd](../scripts/main.gd): Top-level menu callbacks, online session wiring, disconnect/error recovery, and single-player restoration.
- [relay/src/](../relay/src): Production TypeScript UDP relay and `MatchAuthority`.
