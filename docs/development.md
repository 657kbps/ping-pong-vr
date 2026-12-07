# Development & Maintenance

## Directory & Asset Conventions

- `scripts/` contains runtime GDScript modules (including `scripts/i18n.gd`), `scenes/` stores Godot scenes, `tools/` holds developer utilities, and `tests/` contains regression suites and fixed test fixtures.
- Always preserve `.gd.uid`, `.gdshader.uid`, and `.import` metadata files; they store stable resource identifiers and import parameters. `.godot/` is a regenerable local cache and must not be committed.
- Fixed test inputs reside in `tests/fixtures/`, and test outputs are written to `tests/results/` (excluded from Godot scanning via `.gdignore` and from Git via `.gitignore`).
- `.tools/`, `build/`, and `dist/` are reserved for local toolchains, intermediate build staging, and final deliverables. Keystores and passwords must never be committed; preserve `build/keystore/` when cleaning `build/`.
- Windows defaults to the **Mobile / D3D12** renderer, while Android/PICO uses **Compatibility**. Validate rendering changes on each target platform independently rather than substituting desktop frame rates for headset performance.

Formatting and line endings follow [.editorconfig](../.editorconfig) and [.gitattributes](../.gitattributes). Match the conventions of the file being edited.

## Routine Development Workflow

Run commands from the repository root (substitute your full Godot executable path if `godot` is not on `PATH`):

```sh
godot --headless --xr-mode off --editor --import --path .
python3 tests/run_tests.py
```

After modifying tracking, collision, aerodynamics, or AI, run across all target display pacing rates:

```sh
python3 tests/run_tests.py --fps 72 90 120
```

Changes to rendering or device experience require graphical previews and on-device headset verification. Documentation-only updates require verifying commands, paths, links, and configuration consistency.

### Scene & Art Updates

[scenes/arena.tscn](../scenes/arena.tscn) is the serialized static hall. [scripts/room_builder.gd](../scripts/room_builder.gd) serves as the programmatic scene source, and [tools/bake_arena.gd](../tools/bake_arena.gd) overwrites `arena.tscn` from `RoomBuilder`—inspect existing manual adjustments before running it:

```sh
godot --headless --xr-mode off --path . --script res://tools/bake_arena.gd
```

This command serializes scene geometry only; it does not bake Cycles lightmaps. Models, UV2 maps, and lightmap atlases must be updated together as described in [Rebaking & Model Updates](rebaking.md).

All runtime assets are checked into the repository, while original Blender source files and full-resolution raw audio masters reside in local `.tools/` or external art workspaces. Fresh checkouts can run and test all existing runtime assets directly; rebaking requires obtaining the source `.blend` files and external textures first. Do not delete those source inputs when cleaning local tool directories.

### Ball Trail & Haptic Feedback

The ball trail uses a fixed monochrome white ribbon; ball speed only controls the minimum threshold (`TRAIL_MIN_SPEED`) below which the trail clears. When tuning trail opacity or length, inspect actual speed distributions from `trajectory_sample` and `paddle_hit` telemetry in `tests/results/`, and verify readability inside the headset.

Paddle impact haptics use standard OpenXR `haptic` output actions bound for PICO 4, Oculus Touch, and Khronos generic controllers in `openxr_action_map.tres`, avoiding vendor-specific code branches. `PADDLE_HAPTIC_*` maps relative normal impact speed (typically 2.5–6.5 m/s in rallies, ~10 m/s on smashes) to 0.18–1.0 amplitude, 35–85 ms duration, and 160 Hz frequency (compatible with the PICO 4 broadband actuator's 50–500 Hz range; avoid 0 Hz or sub-20 ms pulses on the hit path). Perceived strength, latency, and frame stability must be verified on device.

## Internationalization (i18n)

All user-facing text is centralized in [scripts/i18n.gd](../scripts/i18n.gd) (`I18n`), supporting English (`en`) and Simplified Chinese (`zh`):

- On startup, `I18n` checks for `--locale=<code>` CLI overrides and otherwise inspects `OS.get_locale()`. Any `zh*` locale resolves to `"zh"`; all other or empty locales fall back to `"en"`.
- Translation parity between `_EN` and `_ZH` is enforced automatically by `tests/menu_flow_test.gd`, alongside dynamic UI switching checks across `GameMenu`, `GameHUD`, and `ServeIndicator`.
- Never hardcode user-visible strings directly in scripts; add keys to both `_EN` and `_ZH` in `scripts/i18n.gd` and route UI updates through `I18n.t()` / `I18n.tf()`.

## Logging & Issue Reproduction

Desktop debug builds and `--debug-log` runs enable telemetry logging; on Android, detailed telemetry is enabled only in diagnostics APKs and disabled in release APKs. Desktop logs write to `debug_session.log` in the project root (falling back to `user://` if unwritable); Android writes per-session logs under the app-specific external `debug_logs/` directory for ADB retrieval. Pass `--no-debug-log` to suppress player logs (used by automated test runners by default). See [Android / PICO Build Guide](apk-build.md#51-interactive-diagnostics-apk) for diagnostics APK packaging and log extraction.

Core logged events include `PADDLE_HIT`, `HIT_RESPONSE`, `RACKET_MOTION`, `NEAR_MISS`, `MISS_POSE`, and `AI_DECISION`. Difficulty changes emit `ai_difficulty` JSONL records, and match phase transitions emit `match_phase` JSONL records containing difficulty, score, and server state. Periodic telemetry runs at 10 Hz and cannot reconstruct millisecond-level contact timing on its own; use [Close-Range Collision Capture](pico-collision-capture.md) for sub-frame contact and pose-offset auditing.

When filing bug reports, include engine version, target platform, headset/OpenXR runtime, reproduction steps, active quality settings, and relevant logs. Both release and interactive diagnostics APKs ignore legacy `performance.json` overrides; confirm the build mode before re-testing older configurations.

## Version Control

Commit source scripts, scenes, runtime assets, `.import` settings, `.uid` files, test fixtures, and documentation. Generated outputs, editor caches, local toolchains, and signing credentials are excluded by [.gitignore](../.gitignore).

This `single-player` branch retains only the runtime display-referred AgX PNG lightmap atlases (`cycles_hall_agx.png` and `cycles_table_agx.png`). Non-runtime linear HDR EXR source atlases (`cycles_hall.exr` and `cycles_table.exr`) are excluded here to stay under standard Git file-size limits; they remain on the local `main` branch for rebaking or `--linear-atlas` diagnostics.
