# Six-Tier AI & Physical Shot Planning

The menu and match controller share six AI difficulty tiers: **Beginner**, **Normal** (default), **Amateur**, **Pro**, **Master**, and **Unbeatable**. Both starting and restarting a match apply the selected tier to the match controller and AI agent.

## Difficulty Tiers

| Tier | Max Move Speed (m/s) | Reaction Delay (ms) | Max Prediction Rate (Hz) | Max Swing Speed (m/s) | Primary Policy |
| --- | ---: | ---: | ---: | ---: | --- |
| Beginner | 3.55 | 175 | 36 | 2.9 | Slow, high-arc central feeds providing attacking opportunities |
| Normal | 3.95 | 140 | 45 | 3.8 | Lower-arc feeds with faster recovery |
| Amateur | 5.2 | 85 | 60 | 5.2 | Introduces push and topspin, aiming for open space |
| Pro | 7.0 | 45 | 90 | 7.0 | Sidespin, depth variation, body shots, high-ball smashes |
| Master | 10.0 | 20 | 120 | 10.0 | Cross-rally rotation of loop, sidespin, push, high-arc, banana flick, counter, and placement |
| Unbeatable | 40.0 | 0 | 180 | 16.0 | Per-physics-step reading, fastest recovery, maximum swing budget, full tactical repertoire |

Parameters are defined in [ai_player.gd](../scripts/ai_player.gd). Physics stays fixed at 180 Hz; display refresh rate does not alter AI difficulty. Reaction delay starts upon detecting an incoming ball: after ~75 ms of visual lag, coarse lateral tracking at ready height is permitted, while full trajectory prediction and swing solving begin once the reaction window elapses. Prediction frequency throttles solver invocations, while paddle pose updates on every physics tick. The 36 Hz minimum rate ensures timely replanning after table bounces or net touches.

No tier includes artificial intentional misses. Beginner and Normal search via real rubber contact for slow, high-arc feeds toward the player (targeting ~1.55 m and ~1.40 m flight apexes with light spin) while still requiring legal bounces. If an extreme incoming shot exceeds a tier's interception window or yields no feasible technical return, the AI moves toward the post-bounce intercept point to block rather than freezing in idle.

## Tactics & Physical Shot Execution

Lower tiers target forgiving central zones. Higher tiers read the player's paddle position to aim for open table space (or alternate corners with body shots and short balls when the player stays centered) and bias recovery toward the expected return angle. Pro and above persist tactical shot sequences across points to avoid repetitive openings: Pro cycles a 12-shot sequence emphasizing drives and loops with sidespin, banana flicks, counters, and drop shots; Master and Unbeatable cycle a 16-shot sequence with higher advanced-shot frequency and at most one lob. High balls are converted to smashes when eligible. Attacking candidates prioritize requested technique and ball speed, suppressing unnecessary lobs while keeping safe blocks available as fallback.

Techniques emerge from blade orientation and normal/tangential paddle velocity: downward brushing generates backspin push, upward brushing produces topspin, lateral brushing creates sidespin, and upward-lateral brushing produces banana flicks. The solver evaluates post-contact ball velocity and spin using the exact rubber contact model and verifies flight against shared aerodynamics, net clearance, and table bounds. Spin techniques validate outgoing spin components, smashes verify minimum speed, and lobs verify a flight apex of at least 1.65 m (optimizing toward ~2 m).

Every return arises from real physical paddle-ball collision; the AI never teleports the ball, overrides ball velocity/spin directly, or enlarges its paddle collider. The AI paddle remains physically solid whenever visible and unpaused—including ready, un-planned, follow-through, point-pause, and game-over states—while scoring rules ignore dead-ball contacts separately. The 40 m/s Unbeatable movement speed reflects the game's paddle velocity limit as a deliberately heightened challenge tier.

Serves reuse the standard toss/launch event interface across six serve types (topspin, backspin, left sidespin, right sidespin, sidespin-backspin combo, and no-spin), drawn from shuffled bags that avoid immediate back-to-back repeats across bag boundaries. Spin magnitude scales with tier, while origin X/Y/Z, spin strength, depth, and lateral placement are sampled independently (equal short/long probability). Rust velocity candidates adjust lateral aim for sidespin and apply continuous velocity jitter so distinct serves are not quantized to identical speeds. Toss start and launch share the resolved origin.

Rust validates legal own-side and receiver-side bounces, retrying with reduced spin if no valid serve is found. Serve search is amortized across the toss window (up to 4 candidate trajectories per physics tick, completing within 150 ticks). Diagnostic logging records chosen type, origin, target, velocity, and requested vs. actual spin.

## Architecture & Performance

- [ai_player.gd](../scripts/ai_player.gd): Manages `READY`/`TRACK`/`STRIKE`/`RECOVER` state transitions, reaction timing, serve bag randomization, tactics, and executable paddle targets.
- [ai_stroke_motion.gd](../scripts/ai_stroke_motion.gd): Maintains continuous position, velocity, acceleration, quaternion, and angular velocity state. Ready/recover phases use bounded damped tracking; strikes use quintic Hermite trajectories to hit both contact position and solver-prescribed velocity simultaneously without snapping on unreachable endpoints. Allocated once per AI with zero per-step node or `Array`/`Dictionary` allocations.
- [ai.rs](../rust/physics_core/src/ai.rs): Implements streaming interception without point-array allocation, searching 60 safe candidates, 63 technique candidates, and up to 54 local refinement candidates (plus 60 fixed block candidates when low-tier soft feeds fail). Unchanged failed plans retry at most every 100 ms, while bounces, net touches, new shots, or significant trajectory shifts trigger immediate replanning.
- [lib.rs](../rust/godot_bridge/src/lib.rs): Holds an independent native planner per AI and exposes scalar/vector getters with zero `Dictionary`/`Array`, node, or closure allocations on interception/stroke hot paths.
- [native_physics.gd](../scripts/native_physics.gd): Increments a profile version counter on successful loads so persistent planners synchronize parameters and rubber presets only on version changes.

Initial target selection adds a continuous penalty for low contacts (`Y < 0.96 m`) so low-bouncing short balls are intercepted earlier while falling slowly rather than near the second bounce. Replanning preserves the active contact plane to prevent 60 Hz prediction sampling from drifting contact times forward under 180 Hz execution. Once a predicted bounce is observed, only bounce state updates; if contact point, arrival velocity, and spin remain stable, the existing stroke plan is retained without last-millisecond face swaps.

The AI uses a right-handed shakehand grip facing world `-X` (world `-Z` is forehand, `+Z` is backhand), idling at waist height (`Y ≈ 0.94 m`) with a ~20° upward blade tilt, subtle midline tuck, and gentle idle breathing sway. Midline selection uses hysteresis, preferring backhand for short flicks. Forehand uses local `+Z` rubber and backhand uses local `-Z` rubber, synchronized with the native solver; late arrivals retain the most reachable face, and face selection locks per stroke to avoid flipping across the midline.

Position and rotation use staggered transition windows: backswing draws back up to 0.22 m with hip/body preparation, wrist rotation enters its timed profile early, and the final ~75 ms locks the solved normal while rotating the blade head upward for brush spin (or slight downward slice for pushes/drops). Bounded angular-velocity servoing tracks continued rotation after arrival without step oscillation. Poses commit two fixed physics steps ahead to align Jolt target consumption with native ball sweeps, bounded by per-tier linear and angular velocity/acceleration limits.

Table clearance is checked along a uniform entry segment up to 35 ms long with an 18 mm safety margin during solving; runtime motion computes the lowest point of both blade and handle so rotation cannot clip through the table (including off-table low scoops).

When no intercept is found, Rust evaluates whether an unbounced incoming ball will fly out using shared aerodynamics, table geometry, and net bounds. On confirmed out-of-bounds balls, the AI starts a natural approach and halts/retracts at a randomized pre-crossing ratio (~26%–68%) while maintaining blade/handle clearance from the live ball path without disabling solid collisions or dodging unnaturally early. Balls that bounce legally on the AI half continue to be pursued even past the endline.

## Body Constraints, Human-Like Error & Continuous Style

An invisible right-arm kinematic model ([ai_body_motion.gd](../scripts/ai_body_motion.gd)) adds zero render nodes or rigid bodies. Torso motion follows target depth/lateral offset with independent speed/acceleration limits and bounded forward lean; upper arm (~0.34 m) and forearm-to-handle (~0.43 m) reach bounds constrain backswing, strike, and follow-through targets before entering the continuous motion driver, backed by analytical two-bone IK for elbow drop and wrist limits.

Per-tier estimation and execution noise caps (multiplied by a per-shot bounded triangular sample and a 0.18–1.0 incoming shot difficulty factor):

| Tier | Velocity Est. | Spin Est. | Timing (ms) | Face Angle (rad) | Execution Speed (m/s) |
| --- | ---: | ---: | ---: | ---: | ---: |
| Beginner | 0.016 | 0.080 | 6.0 | 0.0060 | 0.025 |
| Normal | 0.009 | 0.050 | 4.0 | 0.0040 | 0.018 |
| Amateur | 0.006 | 0.030 | 2.5 | 0.0025 | 0.012 |
| Pro | 0.003 | 0.015 | 1.5 | 0.0015 | 0.007 |
| Master | 0.001 | 0.006 | 0.6 | 0.0006 | 0.003 |
| Unbeatable | 0 | 0 | 0 | 0 | 0 |

Triangular noise samples are drawn once per incoming shot. Noise affects only planning and commanded paddle motion—never ball physics, bounce legality, or out-of-bounds clearance. Under high pressure (stretched reach, rushed time, unstable torso), the AI scales down swing speed, wrist brush, target speed, and spin while tightening placement toward safer zones, falling back to defensive blocks when severely rushed.

Shot targets sample depth, lateral placement, net clearance height, speed, and spin bias continuously within bounded triangular distributions. After grid refinement, the solver runs up to two coordinate-descent passes (at most 16 candidates total) tuning pitch, yaw, forward drive, and brush speed, accepting only strictly improving legal shots without unbounded Newton iterations.

## Verification & Boundaries

Run the following suites and evaluate results from the current run logs (do not cite historical pass counts or timings):

```sh
python3 scripts/build_native_physics.py linux --test
CARGO_HOME="$PWD/.cargo-cache" cargo test --locked --manifest-path rust/Cargo.toml --workspace
python3 tests/run_tests.py --fps 72 90 120
godot --headless --xr-mode off --path . --script res://tests/native_performance_probe.gd
CARGO_HOME="$PWD/.cargo-cache" cargo bench --locked --manifest-path rust/Cargo.toml -p pingpong_core --bench physics
```

- [ai_test.gd](../tests/ai_test.gd): Validates all six difficulty tiers, feed heights, full-paddle table clearance, spin shots, shuffled serves, historical net-cord inputs, compound spin, wide angles, actual paddle face/speed, continuous rallies, technique diversity, and the [PICO short-ball and own-half fixture](../tests/fixtures/pico_ai_short_and_own_half.json).
- [ai_motion_test.gd](../tests/ai_motion_test.gd): Checks translational/angular first and second differences, short-deadline non-teleportation, dual-sided forehand/backhand usage, handle orientation, late-ball face persistence, reset continuity, and timed contact arrival. Export live motion traces via:
  ```sh
  godot --headless --xr-mode off --path . --fixed-fps 90 \
    --scene res://tests/ai_test.tscn -- --no-debug-log --motion-trace
  python3 tests/analyze_pico_motion_test.py
  python3 tools/analyze_pico_motion.py <physics_telemetry.jsonl> --output tests/results/paddle-motion.json
  godot --headless --xr-mode off --path . --script res://tests/ai_motion_probe.gd
  ```
- [create_ai_motion_review.py](../tools/create_ai_motion_review.py): Generates an offline slow-motion HTML comparison of PICO captures, analysis JSON, and live AI traces.

"Unbeatable" denotes the top difficulty tier and zero artificial error policy—not a mathematical proof of winning against every conceivable velocity, spin, or custom physics profile. The current interception search covers ~1.6 s, `X = 0.20–2.55 m`, lateral `±1.28 m`, and minimum height `0.85 m`; extreme low bounces or out-of-window shots may still miss. Sustained VR performance, tracking latency, and real-match intensity must be verified on headset hardware.
