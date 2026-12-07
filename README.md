# Ping Pong VR

![Ping Pong VR](docs/banner.png)

Ping Pong VR is a single-player virtual reality table tennis application built on **Godot 4.7.2**, **OpenXR**, and a **Rust native physics engine** (with Jolt Physics handling paddle rigid bodies and controller tracking). Designed for standalone and PC VR headsets with dual six-degree-of-freedom controllers, it provides matches against a six-tier AI opponent, match scoring, dominant-hand selection, bilingual localization (English and Simplified Chinese, defaulting to the system locale with English fallback), and an interactive physics test range.

The rendering and simulation pipeline combines offline Blender Cycles lightmap atlases, runtime static batching, a single-mode deformable soft net, material-differentiated impact audio, and controller-specific OpenXR haptic feedback. Desktop windows mirror VR output or support development previews, while headless execution supports automated regression testing.

## System Requirements

| Purpose | Requirements |
| --- | --- |
| Editor & Runtime | **Godot 4.7.2 stable**; Rust GDExtension for ball, paddle-contact, and soft-net physics; Jolt Physics for paddle rigid bodies and XR tracking |
| VR Play | OpenXR-compatible headset, dual controllers, and an active OpenXR runtime (such as SteamVR, PICO Connect, or Quest Link) |
| Automated Testing | Godot 4.7.2, Python 3 (or PowerShell 7); standard regression suites run headless without a headset |
| Android / PICO Packaging | Matching Godot 4.7.2 Android export templates, Android SDK, JDK, `apktool`, PICO OpenXR loader, and local signing credentials (see [APK Build Guide](docs/apk-build.md)) |
| Lighting & Asset Rebaking (Optional) | Blender 5.2 series with Cycles OptiX GPU support and original source `.blend` files (see [Rebaking Guide](docs/rebaking.md)) |

All runtime GLB models, textures, lightmap atlases, fonts, and audio assets are stored in the repository. Local engine binaries, SDKs, signing keystores, APKs, and editor import caches are excluded from version control.

## Quick Start

Run commands from the repository root. Replace `godot` with the full path to your Godot 4.7.2 executable if it is not on `PATH`.

```sh
# Import project resources on a fresh checkout or after updating assets
godot --headless --xr-mode off --editor --import --path .

# Open the project in the Godot editor
godot --editor --path .

# Launch in VR (requires an active OpenXR runtime)
godot --path .
```

In graphical mode, the application exits with an error if no OpenXR runtime is available. The player stands at the `-X` end of the table, with the table center at the world origin.

To inspect the scene in the editor without a headset, open [scenes/main.tscn](scenes/main.tscn) or [scenes/arena.tscn](scenes/arena.tscn) and select `EditorPreviewCamera` in `main.tscn`. The ball, paddles, player rig, and scoreboard UI are instantiated dynamically at runtime.

## Gameplay & Controls

Upon launch, aim either controller ray at the floating flat VR menu and press **Trigger** or **Grip** to choose AI difficulty, match format, and dominant hand, then select **Start Match**. Supported formats are Best of 1, Best of 5, and Best of 7; each game is played to 11 points with a two-point lead required to win.

| Input | Action |
| --- | --- |
| Free-hand Trigger / Grip (Hold) | Summon the ball into the free hand during serve preparation |
| Free-hand Lift + Release | Toss the ball using the controller's real upward velocity |
| Paddle-hand Swing / Wrist Motion | Strike the ball; bat speed, face angle, and tangential brushing govern outgoing velocity and spin |
| Left Thumbstick | Planar locomotion |
| Right Thumbstick | Continuous yaw rotation and pitch adjustment |
| A / B / X / Y or Menu / Select | Pause or resume the match |
| Pause Menu: Restart | Apply updated format, AI level, and dominant hand, then restart the match |
| Menu: Quit | Exit the application |

After closing or resuming from a menu, the free-hand trigger/grip must be released before a ball can be summoned, preventing accidental ball grabs from menu clicks. Ball summoning is disabled during live rallies.

### AI Difficulty Tiers

Single-player mode provides six AI difficulty tiers: **Beginner**, **Normal** (default), **Amateur**, **Pro**, **Master**, and **Unbeatable**. Menu changes take effect when starting or restarting a match. Beginner and Normal feed slower, higher-arc returns toward the center to create attacking opportunities; Amateur and above progressively introduce push, topspin, sidespin, placement variation, and spin serves; Master and Unbeatable chain multi-shot tactical sequences across rallies, with Unbeatable operating at zero reaction delay and per-physics-step prediction. See [AI Architecture & Planning](docs/ai.md) for parameters, kinematics, and validation boundaries.

### Physics Test Range

```sh
godot --path . -- --test-range
```

The interactive Test Range provides 30 cm drop, 100 cm drop, topspin loop, backspin float, sidespin curve, continuous rally feed, and serve practice modes. Press **A / X** to cycle modes, **Trigger** to launch, and **Grip / B / Y** to reset. Launching the Test Range requires an active OpenXR headset.

## Internationalization (i18n)

All user-facing text (menus, HUD scoreboard, net notices, serve prompts, and the Test Range) is localized via [scripts/i18n.gd](scripts/i18n.gd):

- **Default Behavior**: Automatically detects the operating system locale via `OS.get_locale()` (and optional `--locale=<code>` CLI override).
- **Supported Locales**: English (`en`) and Simplified Chinese (`zh`, matched from `zh*` system locales).
- **Fallback**: Any unsupported or empty system locale falls back cleanly to **English (`en`)**.

## Automated Verification

Import project assets before running tests on a fresh checkout:

```sh
# Build native physics extension and run Rust workspace tests
python3 scripts/build_native_physics.py linux --test
CARGO_HOME="$PWD/.cargo-cache" cargo test --locked --manifest-path rust/Cargo.toml --workspace

# Run the full Godot headless regression suite (90 FPS pacing; 180 Hz fixed physics)
python3 tests/run_tests.py
python3 tests/run_tests.py --fps 72 90 120
```

On Windows, run `./tests/run_tests.ps1 -Godot $godot`. The test runners validate pass/fail markers, non-zero check counts, process exit codes, and engine/script diagnostics. Logs are written to the gitignored `tests/results/` directory.

Automated headless suites verify numerical accuracy and application logic; hit feel, tracking latency, visual fidelity, and sustained 90 FPS must still be validated on target VR hardware. See [Testing & Diagnostics](tests/README.md) for the complete test matrix.

## Project Structure

```text
ping-pong-vr/
├── addons/pingpong_physics/ # GDExtension manifest and compiled native binaries
├── assets/                  # 3D models, textures, Cycles lightmaps, fonts, audio, materials
├── docs/                    # Technical documentation (physics, lighting, builds, performance)
├── physics_profiles/        # JSON physics parameter profiles and schema
├── rust/                    # Rust workspace: physics_core, godot_bridge, calibrate
├── scenes/                  # main.tscn, arena.tscn
├── scripts/                 # GDScript runtime modules (gameplay, XR, UI, i18n)
├── shaders/                 # Custom spatial shaders (soft net, flat UI, net reflection)
├── tests/                   # Godot/Python regression suites, fixtures, and local results
├── tools/                   # Baking, preview, APK packaging, and device telemetry tools
├── project.godot            # Godot project configuration
└── export_presets.cfg       # Android/PICO export preset (excludes signing credentials)
```

Local directories `.tools/`, `build/`, `dist/`, `tests/results/`, `rust/target/`, and `.cargo-cache/` are excluded from version control.

### Key Runtime Modules

| Module | Responsibility |
| --- | --- |
| [scripts/main.gd](scripts/main.gd) | OpenXR initialization, scene assembly, quality/performance setup, and mode orchestration |
| [scripts/i18n.gd](scripts/i18n.gd) | System-locale detection, English fallback, and centralized `en`/`zh` translation tables |
| [scripts/human_player.gd](scripts/human_player.gd) / [scripts/paddle.gd](scripts/paddle.gd) | XR controller attachment, ball summon/toss mechanics, tracking, and paddle rigid body |
| [scripts/ball.gd](scripts/ball.gd) / [scripts/game_constants.gd](scripts/game_constants.gd) | Ball aerodynamics, contact dispatch, and shared table/rubber constants |
| [scripts/ai_player.gd](scripts/ai_player.gd) / [scripts/trajectory.gd](scripts/trajectory.gd) | Six-tier AI interception planning, stroke kinematics, and trajectory prediction |
| [scripts/match_controller.gd](scripts/match_controller.gd) | Single-player match state machine, serve rules, scoring, and match progression |
| [scripts/room_builder.gd](scripts/room_builder.gd) / [scripts/soft_net.gd](scripts/soft_net.gd) | Arena assembly and single-mode deformable soft net |
| [scripts/cycles_static_batching.gd](scripts/cycles_static_batching.gd) | Startup static lightmap batching from current geometry, UV2, and materials |

## Rendering, Builds & Maintenance

The project targets **Mobile / D3D12** on Windows and **Compatibility** on Android/PICO, with XR render scale `1.0`, 4× MSAA on mobile (2× desktop default), fixed foveated rendering level 1 (`foveation_dynamic = false`), and requests **90 Hz** display refresh rate when advertised by the OpenXR runtime. Static lighting uses Cycles lightmap atlases, while dynamic balls and paddles use lightweight contact shadows. Note that requesting 90 Hz does not guarantee sustained 90 FPS on device.

### Documentation Index

- [Development & Maintenance Conventions](docs/development.md): Directory boundaries, formatting, asset imports, logging, and repository hygiene
- [Six-Tier AI & Shot Planning](docs/ai.md): Difficulty presets, tactical policies, native solver, and performance boundaries
- [Native Physics Builds](docs/native-physics.md): Rust GDExtension compilation, backend ownership, and profile resolution
- [Physics Measurements](docs/physics-measurements.md): Empirical data sources, aerodynamic/contact conversions, and holdout methodology
- [Physics Calibration & Telemetry](docs/physics-calibration.md): `physics-calibrate` CLI, holdout pipeline, and telemetry formats
- [Close-Range Collision Capture](docs/pico-collision-capture.md): Opt-in paddle collision capture, analyzer usage, and JSONL schema
- [Lighting Pipeline](docs/lighting.md): Cycles lightmap atlases, AgX display workflow, dynamic lights, and shaders
- [Rebaking & Model Updates](docs/rebaking.md): Cycles baking, paddle wood texture baking, and offline net reflections
- [Performance & Maintenance](docs/performance.md): Static batching, guarded backface culling, and verification boundaries
- [Single-Mode Soft Net](docs/net-modal-bow.md): Deformable net model, vertex lighting, and allocation constraints
- [Net Notice & UI Copy](docs/net-notice-texts.md): In-match net notice wording, timing, colors, and localization keys
- [Android / PICO Build Guide](docs/apk-build.md): Toolchain setup, keystore configuration, release obfuscation, and diagnostics APKs
- [Testing & Diagnostics](tests/README.md): Full Godot, Rust, Python, and device diagnostic workflows

## License & Assets

This project is licensed under the **GNU General Public License v3.0 (GPL-3.0-or-later)**; see [LICENSE](LICENSE) for the full license text.

Third-party assets retain their respective licenses: font licensing is included in [assets/fonts/OFL.txt](assets/fonts/OFL.txt), and audio provenance and licensing manifests are stored in [assets/audio/impacts/README.md](assets/audio/impacts/README.md).
