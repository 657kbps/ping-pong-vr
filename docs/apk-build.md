# Android / PICO Build Guide

The project exports a base APK using Godot **4.7.2** precompiled Android templates, injects PICO manifest metadata and the OpenXR loader via `apktool`, and then runs `zipalign`, `apksigner`, and integrity verification. Gradle is not used in this workflow.

Windows and Linux build scripts compile the host desktop GDExtension and Android ARM64 extension before running the unified APK post-processing pipeline:

- **Windows**: [tools/build_pico_apk.ps1](../tools/build_pico_apk.ps1) (PowerShell 7)
- **Linux**: [tools/build_pico_apk.sh](../tools/build_pico_apk.sh) (Bash)

Running the exported APK does not require this Android toolchain, and headless desktop tests require only the host native extension. Existing runtime assets require no Blender rebaking prior to packaging.

By default, builds produce the **release** APK; pass `--diagnostics` (Linux) or `-Diagnostics` (Windows) to build the **diagnostics** APK. Both are signed with the local release key under distinct package IDs so they can be installed side by side with isolated storage:

| Mode | Flag | Android Package ID | Default Output |
| --- | --- | --- | --- |
| Release | *(default)* | `com.miragevr.tt` | `dist/PingPongVR-1.0.0-pico-release.apk` |
| Diagnostics | `--diagnostics` / `-Diagnostics` | `com.miragevr.debug_tt` | `dist/PingPongVR-1.0.0-pico-diagnostics.apk` |

Release builds apply private-identifier obfuscation, compressed GDScript bytecode, native symbol stripping, and level-9 lossless ZIP compression. Runtime telemetry and persistent file logging are disabled (`--quiet`), `android:debuggable` is `false`, and legacy `performance.json` overrides are ignored. Diagnostics builds keep `debuggable=true`, readable identifiers, and full gameplay/physics telemetry.

## 1. Common Prerequisites

### 1.1 Signing Keystore

Configure `build/keystore/keystore.properties` (excluded from Git; never commit real credentials):

```properties
storeFile=C:/path/to/release.keystore
storePassword=your-local-password
keyAlias=your-alias
```

`keyPassword` is optional and defaults to `storePassword`. The Windows script reads `storeFile` directly, while the Linux script maps `C:\...` filenames into `build/keystore/` (or uses an absolute Unix path directly). Changing signing keys breaks in-place upgrades on device and requires uninstalling the prior package first.

### 1.2 apktool & PICO OpenXR Loader

Both build scripts require:

- **apktool 3.0.3**: `.tools/apktool.jar` on Windows; `.tools/apktool/apktool.jar` on Linux (overridable via `--apktool`).
- **PICO OpenXR loader**: `.tools/pico-openxr/libopenxr_loader.so` (Android ARM64). The manifest currently targets SDK code `5110`; verify compatibility when updating the loader.

These binaries are excluded from version control and must be provisioned locally on each build host.

### 1.3 Godot Version & Android Export Templates

Install **Godot 4.7.2 stable** and matching export templates containing `android_release.apk`:

- Windows: `.tools/export_templates/android_release.apk`
- Linux: `~/.local/share/godot/export_templates/4.7.2.stable/android_release.apk` (discovered and linked automatically by the Linux script)

[export_presets.cfg](../export_presets.cfg) targets OpenXR, `arm64-v8a`, package `com.miragevr.tt`, version `1.0.0` (code `1`), and the Compatibility renderer via `.mobile` overrides. Physics JSON profiles are included; Rust sources and caches are excluded.

## 2. Building on Windows

### 2.1 Dependencies

| Component | Version / Location | Notes |
| --- | --- | --- |
| Godot | 4.7.2 stable (default `.tools/godot/Godot_v4.7.2-stable_win64_console.exe`) | Override with `-Godot` |
| Android Export Template | `.tools/export_templates/android_release.apk` | Matching Godot 4.7.2 templates |
| Android SDK | Default `%LOCALAPPDATA%\Android\Sdk` | Requires `platform-tools`, Android platform, and `build-tools` 36.0.0; override with `-AndroidSdk` |
| Java | Android Studio JBR or compatible JDK | Uses `JAVA_HOME` or standard JBR paths; override with `-JavaHome` |
| apktool | 3.0.3 at `.tools/apktool.jar` | Official apktool release |
| PICO OpenXR Loader | `.tools/pico-openxr/libopenxr_loader.so` | ARM64 loader from PICO OpenXR SDK |
| Python | Python 3 (`python`) | Cross-platform native build driver; override with `-Python` |
| Rust / MSVC | Rust 1.94.0 + MSVC C++ Build Tools | Requires `x86_64-pc-windows-msvc` and `aarch64-linux-android` targets |
| Android NDK | r27 or newer | Via `-AndroidNdk`, `ANDROID_NDK_HOME`, or `ANDROID_NDK_ROOT` |
| PowerShell | PowerShell 7 (`pwsh`) | Executes `tools/build_pico_apk.ps1` |

### 2.2 First-Time Setup

```powershell
rustup target add x86_64-pc-windows-msvc aarch64-linux-android --toolchain 1.94.0
python ./scripts/build_native_physics.py windows --arch x86_64 --test

$godot = '.\.tools\godot\Godot_v4.7.2-stable_win64_console.exe'
& $godot --headless --editor --import --xr-mode off --path .
```

On a new Windows build machine, configure **Android SDK Path** and **Java SDK Path** under **Editor Settings → Export → Android** inside the isolated `.tools/godot_appdata` profile:

```powershell
$godot = '.\.tools\godot\Godot_v4.7.2-stable_win64_console.exe'
$previousAppData = $env:APPDATA
try {
    $env:APPDATA = Join-Path $PWD '.tools/godot_appdata'
    & $godot --editor --path .
} finally {
    $env:APPDATA = $previousAppData
}
```

### 2.3 Executing the Build

```powershell
pwsh -File ./tools/build_pico_apk.ps1
```

With explicit paths:

```powershell
pwsh -File ./tools/build_pico_apk.ps1 `
    -Godot 'C:/Tools/Godot/Godot.exe' `
    -JavaHome 'C:/Program Files/Android/Android Studio/jbr' `
    -AndroidSdk 'C:/Android/Sdk' `
    -BuildToolsVersion '36.0.0' `
    -AndroidNdk 'C:/Android/Sdk/ndk/27.2.12479018' `
    -OutputName 'PingPongVR-1.0.0-pico-release.apk'
```

Optional flags: `-Diagnostics` builds the diagnostics APK; `-KeepOptionalLinearAtlases` retains large linear EXR atlases. Missing prerequisites fail immediately without silent fallback builds.

## 3. Building on Linux

### 3.1 Dependencies

| Component | Version / Location | Notes |
| --- | --- | --- |
| Godot | 4.7.2 stable (`godot` or `.tools/godot/Godot_v4.7.2-stable_linux.x86_64`) | Override with `--godot` |
| Android Export Template | `~/.local/share/godot/export_templates/4.7.2.stable/android_release.apk` | Also checks `.tools/export_templates/` |
| Android SDK | `ANDROID_HOME` / `ANDROID_NDK_ROOT` (default `~/Android/Sdk`) | Requires `platform-tools`, platform, and `build-tools` 36.0.0; override with `--android-sdk` |
| Java | Android Studio JBR or JDK (`JAVA_HOME`) | Override with `--java-home` |
| apktool | 3.0.3 at `.tools/apktool/apktool.jar` | Override with `--apktool` |
| PICO OpenXR Loader | `.tools/pico-openxr/libopenxr_loader.so` | Override with `--pico-loader` |
| Python | Python 3 (`python3`) | Override with `--python` |
| Rust | 1.94.0 + `aarch64-linux-android` target | Pinned via `rust/rust-toolchain.toml`; supports local `.rustup-home` |
| Android NDK | r27 or newer | Via `ANDROID_NDK_HOME` or `--android-ndk` |
| Shell | Bash 4+ | Executes `tools/build_pico_apk.sh` |

### 3.2 First-Time Setup

```sh
rustup target add aarch64-linux-android --toolchain 1.94.0

# Optional: project-local rustup/cargo isolation if ~/.rustup is read-only
export RUSTUP_HOME="$PWD/.rustup-home"
export CARGO_HOME="$PWD/.cargo-cache"
rustup toolchain install 1.94.0 --profile minimal --target aarch64-linux-android

export JAVA_HOME=/path/to/android-studio/jbr
export ANDROID_HOME="$HOME/Android/Sdk"
export ANDROID_NDK_HOME="$ANDROID_HOME/ndk/28.2.13676358"

mkdir -p .tools/apktool .tools/pico-openxr
curl -L -o .tools/apktool/apktool.jar \
  https://github.com/iBotPeaches/Apktool/releases/download/v3.0.3/apktool_3.0.3.jar
cp /path/to/pico-openxr/libopenxr_loader.so .tools/pico-openxr/
```

The Linux script manages project-local `.godot_localappdata` / `.godot_appdata` directories automatically, writing Android SDK, Java SDK, and debug keystore entries without modifying user-global Godot configuration.

### 3.3 Executing the Build

```sh
./tools/build_pico_apk.sh
```

With explicit overrides:

```sh
./tools/build_pico_apk.sh \
  --godot /usr/bin/godot \
  --java-home "$JAVA_HOME" \
  --android-sdk "$ANDROID_HOME" \
  --android-ndk "$ANDROID_NDK_HOME" \
  --build-tools-version 36.0.0 \
  --output-name PingPongVR-1.0.0-pico-release.apk
```

Optional flags: `--skip-host-build` (skips host extension build/test when already up to date), `--keep-optional-linear-atlases`, `--apktool`, `--pico-loader`, and `--python`.

### 3.4 Packaging Pipeline Summary

1. Build and test the host desktop GDExtension, then cross-compile the Android ARM64 extension.
2. Stage an isolated project copy under `build/apk-stage-release/` or `build/apk-stage-diagnostics/`, inject package/logging settings (and obfuscation + native symbol stripping in release mode), and run `godot --export-release Android`.
3. Decode with `apktool` and insert `pvr.app.type=vr`, `pvr.sdk.version=Godot OpenXR 4.7.2`, and `pxr.sdk.version_code=5110`.
4. Embed `lib/arm64-v8a/libopenxr_loader.so`.
5. Strip optional linear EXR `.ctex` imports unless `--keep-optional-linear-atlases` is passed, keeping the AgX PNG atlases.
6. Repackage with `apktool` (applying DEFLATE level 9 to release libraries/assets while leaving `resources.arsc` uncompressed and setting `extractNativeLibs=true`), `zipalign`, `apksigner`, verify, and write `.sha256` into `dist/`.

`build/.gdignore` and `dist/.gdignore` prevent Godot from scanning intermediate decoded APK files.

## 4. Verification & Installation

```sh
# Linux verification and install
BT="$ANDROID_HOME/build-tools/36.0.0"
APK=./dist/PingPongVR-1.0.0-pico-release.apk
"$BT/apksigner" verify --print-certs --verbose "$APK"
"$BT/zipalign" -c -p 4 "$APK"
"$BT/aapt2" dump badging "$APK"
sha256sum "$APK"
adb install -r "$APK"
```

On Windows PowerShell, use `apksigner.bat`, `zipalign.exe`, `aapt2.exe`, and `Get-FileHash`. If an installed app was signed with a different key, uninstall it before installing (`adb install -r -d` cannot bypass signature mismatches).

## 5. Optional & Diagnostics Builds

### 5.1 Interactive Diagnostics APK

```sh
# Linux
./tools/build_pico_apk.sh --diagnostics

# Windows PowerShell
pwsh -File ./tools/build_pico_apk.ps1 -Diagnostics
```

Install and launch:

```sh
adb -s DEVICE_SERIAL install -r dist/PingPongVR-1.0.0-pico-diagnostics.apk
adb -s DEVICE_SERIAL shell am start -n com.miragevr.debug_tt/com.godot.game.GodotAppLauncher
```

Diagnostics mode configures `com.miragevr.debug_tt`, sets `debuggable=true` (enabling `adb shell run-as com.miragevr.debug_tt`), keeps shipping graphics quality and live head/hand tracking, ignores legacy `performance.json` overrides, and writes per-session logs to `/sdcard/Android/data/com.miragevr.debug_tt/files/` (`debug_logs/`, `physics_telemetry/` JSONL, and `godot-diagnostic.log`). Pull logs before clearing app data or uninstalling:

```sh
adb -s DEVICE_SERIAL pull /sdcard/Android/data/com.miragevr.debug_tt/files/ tests/results/device-diagnostics/
```

### 5.2 Release Obfuscation & Compression

Both build scripts share [tools/apk_build_policy.py](../tools/apk_build_policy.py). Release mode obfuscates private GDScript identifiers (`_foo`) and strips comments inside the staged copy while preserving Godot engine APIs (collected via [tools/export_api_symbols.gd](../tools/export_api_symbols.gd)), string-referenced symbols, serialized scene/resource references, and shader uniforms. GDScript is exported as compressed binary bytecode (`script_export_mode=2`) with no `.gd` source files inside the APK.

`build/release-obfuscation-map.json` stores the local reverse symbol map (never packaged into the APK). Release builds also run `llvm-strip --strip-unneeded` on Android native libraries and apply DEFLATE level 9 compression. Build release and diagnostics modes sequentially on the same workspace to avoid Godot/Cargo cache contention.

After modifying obfuscation policy, verify both policy tests and the full Godot regression suite inside the staged obfuscated copy:

```sh
python3 tests/apk_build_policy_test.py
python3 build/apk-stage-release/tests/run_tests.py --fps 72 90 120
```

## 6. Troubleshooting

- **Missing tools or toolchain mismatch**: Verify Godot 4.7.2 templates, Android SDK `build-tools`, NDK r27+, JDK, `apktool` 3.0.3, and ARM64 PICO loader paths.
- **Godot templates not found**: Check `~/.local/share/godot/export_templates/4.7.2.stable/` on Linux or `.tools/export_templates/android_release.apk` on Windows.
- **Duplicate `.so` / `Multiple ZIP entries`**: Ensure `build/.gdignore` exists, remove any stale `res://build/` entries in `.godot/extension_list.cfg`, and re-import.
- **Keystore or signing errors**: On Linux, `storeFile=C:\...` maps to a matching filename inside `build/keystore/`; use an explicit Unix path if stored elsewhere. Confirm `storePassword`, `keyPassword`, and `keyAlias`.
- **PICO launch failures**: Check ARM64 ABI of `libopenxr_loader.so`, SDK version code, `pvr.*` manifest metadata, and device OpenXR runtime status.
- **Unexpected frame rate**: Confirm release vs. diagnostics logging overhead and re-sample per [Performance & Maintenance](performance.md); requesting 90 Hz does not guarantee sustained 90 FPS.
