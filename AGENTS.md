# AGENTS.md

## Project Overview

Ping Pong VR is a virtual reality table tennis application built on **Godot 4.7.2**, using **OpenXR** for headset and dual-controller tracking, supporting single-player matches against AI, online multiplayer, match scoring, dominant-hand selection, bilingual localization, and a physics test range.

- **Fixed 180 Hz Physics**: Ball dynamics, paddle-ball contacts, and the soft net are implemented exclusively by the **Rust GDExtension** (`pingpong_core` / `godot_bridge`). Jolt Physics is used solely for paddle rigid bodies and controller tracking. No GDScript physics fallback exists; missing native libraries must fail builds or block startup.
- **Mobile XR Rendering**: Static hall and table surfaces rely on offline Blender Cycles lightmap atlases, runtime static batching, and guarded backface culling. Dynamic balls and paddles use lightweight contact-shadow quads.
- **Target Frame Rate**: The application requests **90 Hz** (~11.11 ms/frame budget). Requesting 90 Hz from the OpenXR runtime does not imply sustained 90 FPS on target hardware.
- **Scene Structure**: `scenes/main.tscn` is the runtime entry point; the ball, paddles, player rig, floating menu, and scoreboard UI are instantiated from GDScript. `scenes/arena.tscn` contains the serialized static hall.
- **Headless Mode**: Used for automated regression testing; full graphical execution requires an active OpenXR runtime.
- **Internationalization (i18n)**: All user-facing UI, HUD, net notices, and online lobby text are localized via `scripts/i18n.gd` (`I18n`), supporting English (`en`) and Simplified Chinese (`zh`), defaulting to the system locale (`OS.get_locale()`) with fallback to English (`en`).

## Repository Structure

```text
ping-pong-vr/
├── assets/                  # Models, textures, Cycles lightmaps, materials, fonts, audio
├── scenes/                  # main.tscn, arena.tscn, online_bot.tscn
├── scripts/                 # All runtime GDScript modules
├── shaders/                 # Custom shaders (soft net, flat UI, net reflection)
├── addons/pingpong_physics/ # GDExtension descriptor and compiled native libraries
├── rust/                    # Rust workspace: physics_core / godot_bridge / calibrate
├── physics_profiles/        # JSON physics parameter profiles and schema
├── tests/                   # Godot/Python regression suites, fixtures, local results
├── tools/                   # Baking, preview, APK packaging, and device telemetry tools
├── docs/                    # Build, lighting, physics, multiplayer, and testing docs
├── project.godot            # Godot project and rendering/physics settings
└── export_presets.cfg       # Android/PICO export preset
```

Local environment and build-output directories must **never be committed or edited as source**: `.godot/`, `.tools/`, `build/`, `dist/`, `tests/results/`, `rust/target/`, `.cargo-cache/`. Note that `build/keystore/` stores local signing credentials and must be preserved when cleaning `build/`.

### Primary Runtime Modules

| File | Responsibility |
| --- | --- |
| `scripts/main.gd` | OpenXR initialization, scene assembly, performance setup, and mode orchestration |
| `scripts/i18n.gd` | System-locale resolution, English fallback, and `en`/`zh` translation tables |
| `scripts/ball.gd` / `scripts/paddle.gd` | Ball aerodynamics and contact dispatch; held paddle rigid body |
| `scripts/ai_player.gd` / `scripts/trajectory.gd` | Six-tier AI interception, swing planning, and trajectory prediction |
| `scripts/game_constants.gd` | Shared dimensions, physics constants, rubber presets, and match rules |
| `scripts/match_controller.gd` | Single-player serve, scoring, game/match progression, and pause rules |
| `scripts/online/` | UDP session, server-authoritative match client, PingBall, ADPCM voice, remote proxy; production relay in `relay/` (TypeScript + Biome) |
| `scripts/room_builder.gd` / `scripts/soft_net.gd` | Static arena assembly and single-mode deformable soft net |
| `scripts/native_physics.gd` / `rust/` | Sole Rust physics backend and profile loader |
| `scripts/cycles_static_batching.gd` | Startup static lightmap batching |
| `scripts/static_lighting_optimizer.gd` / `scripts/static_mesh_culling.gd` | Static/dynamic lighting layer separation and guarded backface culling |

## Development Environment & Common Commands

Requires **Godot 4.7.2 stable**; native physics development and tests also require Python 3 and Rust (toolchain pinned via `rust/rust-toolchain.toml`). Execute commands from the repository root with `godot` on `PATH` (or passed via `--godot`).

```sh
# Import project assets on a fresh checkout or after asset updates
godot --headless --xr-mode off --editor --import --path .

# Run graphically (requires OpenXR runtime; headless tests must pass --xr-mode off)
godot --path .

# Build Linux native extension and run Rust tests
python3 scripts/build_native_physics.py linux --test

# Cross-platform Godot regression suite (recommended)
python3 tests/run_tests.py
python3 tests/run_tests.py --fps 72 90 120
python3 tests/run_tests.py --suite physics_test --suite ai_test

# Two-process online E2E (one Node.js relay + two independent Godot bot processes)
# Ensure relay/dist is built first: cd relay && npm run build
python3 tests/online_two_bot_e2e.py

# Rust workspace unit/property tests
CARGO_HOME="$PWD/.cargo-cache" cargo test --locked --manifest-path rust/Cargo.toml --workspace
```

On Windows, build the native extension with `py -3 scripts/build_native_physics.py windows --arch x86_64 --test`. For Android/PICO packaging, see [docs/apk-build.md](docs/apk-build.md). Native tests require the compiled GDExtension to be present; runners validate registration of `PingPongPhysics`, `RustBallKernel`, and `RustSoftNet` first and fail immediately if missing.

## Development Conventions

- **Formatting**: Follow [.editorconfig](.editorconfig) (UTF-8, LF; **Tabs** for GDScript and Godot scene/resource files; **4 spaces** for Python, PowerShell, JSON, and `.mjs`). Preserve existing naming, type annotations, and comment style.
- **Metadata Files**: Preserve `.gd.uid`, `.gdshader.uid`, and `.import` files; never manually edit `.godot/` cache files.
- **Serialized Arena**: `scenes/arena.tscn` is generated from `tools/bake_arena.gd` / `RoomBuilder`; regenerating overwrites manual edits. Inspect existing scene diffs before regenerating.
- **Constants & Profiles**: Shared physical dimensions, speeds, rubber presets, and rule constants belong in `game_constants.gd`; tunable physics parameters belong in schema-v1 JSON under `physics_profiles/`. Avoid duplicating magic numbers across scripts.
- **Mandatory Native Physics**: Rust is the sole physics path (no GDScript fallback). Any change to `rust/` or `native_physics.gd` requires a full native regression run; `NativePhysics.require_runtime()` must prevent startup if any of the three native classes are unavailable.
- **Documentation & Localization**: Keep `docs/` synchronized when changing gameplay, build flows, or performance baselines. Write documentation in formal English. Keep all user-facing strings routed through `I18n` (`scripts/i18n.gd`) with parity across `en` and `zh` and English fallback.
- **Mandatory Two-Process E2E for Multiplayer Changes**: Any change to `scripts/online/`, `relay/`, online menu/HUD flows, post-match/reconnect handling, voice, or wire protocol requires running `python3 tests/online_two_bot_e2e.py` in addition to the Godot online suites (rebuild `relay/` first via `cd relay && npm run build` if `relay/src/` changed). See [docs/online-e2e-testing.md](docs/online-e2e-testing.md).
- **Hygiene**: Never commit keystores, credentials, APKs, logs, test outputs, or local build artifacts.

## Performance First

This is a VR application; performance is a correctness requirement. Every change must account for per-frame and per-physics-step CPU, GPU, and memory overhead.

**Hard Constraints:**

1. **Protect the Frame Budget**: Target **90 Hz** (~11.11 ms end-to-end). Physics runs at a fixed **180 Hz**; do not alter physics tick rate or `max_physics_steps_per_frame` dynamically at runtime.
2. **Zero Hot-Path Allocations**: Do not allocate nodes, `Array`/`Dictionary` instances, temporary strings, materials, or closures inside `_process`, `_physics_process`, physics substeps, or per-ball/per-paddle loops. Cache node references, reuse buffers, and prefer typed GDScript.
3. **Keep Native Physics Allocation-Free**: Do not call back into GDScript from Rust substeps, and do not copy the 147 soft-net particles or large state arrays unless an explicit debug consumer requests them. After modifying `physics_core`, run allocation, numerical consistency, and Criterion benchmark checks.
4. **Preserve the Static Rendering Path**: Static hall surfaces rely on Cycles UV2 atlases, unshaded shaders, static batching, light-layer separation, and guarded backface culling. Do not alter mesh hierarchies, material instances, UV2, render layers, shadow settings, or LODs without re-running `cycles_batching_test` and `dynamic_lighting_test`. The six dynamic soft-net parts must never be merged into static batches.
5. **Control GPU Cost**: Avoid real-time shadow-casting lights, excessive transparent overdraw, full-screen post-processing, and per-frame mesh/texture uploads. Favor shared materials, culling, LODs, and batching, and ensure any new shader supports the mobile Compatibility renderer.
6. **Control Physics Cost**: Keep collision shapes simple with narrow collision layers/masks and bounded CCD sweeps. Do not create/destroy rigid bodies or add raycasts on hot paths.
7. **Do Not Tune XR Defaults from Desktop Results**: Render scale, FFR, MSAA, and refresh-rate defaults are governed by `project.godot` and `docs/performance.md`. Desktop or headless timings do not represent sustained headset FPS. Check for leftover device `performance.json` overrides before re-testing.

**Performance Verification Requirements:**

- Performance changes require explicit **before/after comparisons** recording scene, resolution, MSAA, FFR, refresh rate, device/runtime version, warmup protocol, and sample count, reporting p95/p99 or steady-state FPS rather than single best numbers.
- Reuse `scripts/performance_probe.gd`, `tests/performance_summary_test.py`, `tests/native_performance_probe.gd`, and `tools/run_pico_performance.py`. Write performance logs only to `tests/results/`.
- Headless passes verify logic and numerical consistency only; hit feel, tracking latency, and sustained frame rate require on-device VR validation.

## Testing & Definition of Done

Run regressions matching the scope of your changes (or the full suite when uncertain):

| Change Scope | Minimum Required Verification |
| --- | --- |
| Documentation only | Verify commands, file paths, links, and configuration consistency |
| General GDScript / scenes / i18n | `python3 tests/run_tests.py` |
| Multiplayer / menu entry points | `python3 tests/run_tests.py --suite online_test --suite online_main_test --suite menu_flow_test` + `python3 tests/online_two_bot_e2e.py` (rebuild `relay/` first if `relay/src/` changed) |
| Native physics / `rust/` | Build extension + `cargo test` + `python3 tests/run_tests.py` (including `--fps 72 90 120`) |
| Ball physics, paddles, AI, net | `physics_test`, `hit_lab`, `ai_test`, `soft_net_test`, `net_contact_test` |
| Rendering, materials, batching, lighting | `cycles_batching_test`, `dynamic_lighting_test`, `net_render_test`, `material_test` |
| Performance changes | Above relevant suites + 72/90/120 FPS pacing + device or benchmark data |

**Multiplayer E2E Requirement**: Standard Godot online suites execute within a single process and cannot substitute for two-process E2E. Any multiplayer change must run `python3 tests/online_two_bot_e2e.py` serially (do not run concurrently with other Godot suites to avoid CPU contention) and inspect the resulting `tests/results/e2e-two-bot/<timestamp>/summary.md` and `summary.json`.

Before committing, run `git diff --check` and confirm no untracked artifacts (`tests/results/`, `build/`, `dist/`, `.godot/`, APKs, logs, or keystores) are staged. Never hardcode historical pass counts or device metrics in documentation; cite current run logs instead.

## Reference Documentation

- [README.md](README.md): Project overview, controls, and quick start
- [docs/development.md](docs/development.md): Directory boundaries, asset imports, logging, and version control
- [docs/multiplayer.md](docs/multiplayer.md): Relay startup, room flow, client configuration, and headless bot play
- [docs/online-e2e-testing.md](docs/online-e2e-testing.md): Two-process E2E scenarios, fault injection, visual/voice probes, and pitfalls
- [docs/performance.md](docs/performance.md): Static batching, backface culling, lighting budgets, and validation boundaries
- [docs/native-physics.md](docs/native-physics.md): Rust builds, profile selection, and benchmarks
- [tests/README.md](tests/README.md): Godot/Python regression suites and device diagnostics
- [docs/apk-build.md](docs/apk-build.md): Android / PICO packaging and signing
- [docs/lighting.md](docs/lighting.md) / [docs/rebaking.md](docs/rebaking.md): Lightmap atlases and rebaking workflows
