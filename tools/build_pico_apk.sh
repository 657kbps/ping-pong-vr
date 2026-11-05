#!/usr/bin/env bash
# Build the signed PICO release APK on Linux.
#
# The script mirrors tools/build_pico_apk.ps1: it builds the Rust host and
# Android ARM64 GDExtensions, exports the Godot APK, adds PICO manifest
# metadata and the OpenXR loader, strips optional linear EXR atlases, then
# aligns and signs the result.
set -euo pipefail

ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

OUTPUT_NAME="${OUTPUT_NAME:-}"
GODOT="${GODOT:-}"
JAVA_HOME_ARG="${JAVA_HOME:-}"
ANDROID_SDK="${ANDROID_SDK:-${ANDROID_HOME:-${ANDROID_SDK_ROOT:-$HOME/Android/Sdk}}}"
BUILD_TOOLS_VERSION="${BUILD_TOOLS_VERSION:-36.0.0}"
PYTHON="${PYTHON:-python3}"
ANDROID_NDK="${ANDROID_NDK:-${ANDROID_NDK_HOME:-${ANDROID_NDK_ROOT:-}}}"
APKTOOL_JAR="${APKTOOL_JAR:-}"
PICO_LOADER="${PICO_LOADER:-$ROOT/.tools/pico-openxr/libopenxr_loader.so}"
SKIP_HOST_BUILD=0
KEEP_OPTIONAL_LINEAR_ATLASES=0
DIAGNOSTICS=0

usage() {
    cat <<'EOF'
Usage: tools/build_pico_apk.sh [options]

Options:
  --output-name NAME                 APK filename under dist/ (default: PingPongVR-1.0.0-pico-release.apk)
  --godot PATH                       Godot 4.7.2 executable (default: PATH, then .tools/godot/)
  --java-home PATH                   JDK/JBR home (default: JAVA_HOME, then common install paths)
  --android-sdk PATH                 Android SDK root (default: ANDROID_HOME/ANDROID_SDK_ROOT, then ~/Android/Sdk)
  --android-ndk PATH                 Android NDK r27+ root (default: ANDROID_NDK_HOME/ANDROID_NDK_ROOT, then newest SDK NDK)
  --build-tools-version VERSION      Android build-tools version (default: 36.0.0, then newest installed)
  --python PATH                      Python 3 executable (default: python3)
  --apktool PATH                     apktool JAR (default: .tools/apktool/apktool.jar, then .tools/apktool.jar)
  --pico-loader PATH                 PICO libopenxr_loader.so (default: .tools/pico-openxr/libopenxr_loader.so)
  --keep-optional-linear-atlases     Keep the large cycles_*.exr-*.ctex files
  --diagnostics                     Build com.miragevr.debug_tt with full diagnostics (default: quiet, obfuscated, compressed release)
  --skip-host-build                  Do not build/test the Linux editor GDExtension
  -h, --help                         Show this help

Environment equivalents: OUTPUT_NAME, GODOT, JAVA_HOME, ANDROID_HOME,
ANDROID_SDK_ROOT, ANDROID_NDK_HOME, ANDROID_NDK_ROOT, BUILD_TOOLS_VERSION,
PYTHON, APKTOOL_JAR, PICO_LOADER.

The script uses the project-local .godot_localappdata/.godot_appdata XDG
directories so editor SDK/JDK settings are not leaked to the host profile.
All paths may be absolute or relative to the repository root.
EOF
}

die() {
    printf 'ERROR: %s\n' "$*" >&2
    exit 1
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --output-name) OUTPUT_NAME="${2:?missing value}"; shift 2 ;;
        --godot) GODOT="${2:?missing value}"; shift 2 ;;
        --java-home) JAVA_HOME_ARG="${2:?missing value}"; shift 2 ;;
        --android-sdk) ANDROID_SDK="${2:?missing value}"; shift 2 ;;
        --android-ndk) ANDROID_NDK="${2:?missing value}"; shift 2 ;;
        --build-tools-version) BUILD_TOOLS_VERSION="${2:?missing value}"; shift 2 ;;
        --python) PYTHON="${2:?missing value}"; shift 2 ;;
        --apktool) APKTOOL_JAR="${2:?missing value}"; shift 2 ;;
        --pico-loader) PICO_LOADER="${2:?missing value}"; shift 2 ;;
        --keep-optional-linear-atlases) KEEP_OPTIONAL_LINEAR_ATLASES=1; shift ;;
        --diagnostics) DIAGNOSTICS=1; shift ;;
        --skip-host-build) SKIP_HOST_BUILD=1; shift ;;
        -h|--help) usage; exit 0 ;;
        *) die "unknown option: $1 (use --help)" ;;
    esac
done

BUILD_MODE=release
if [[ "$DIAGNOSTICS" -eq 1 ]]; then BUILD_MODE=diagnostics; fi
OUTPUT_NAME="${OUTPUT_NAME:-PingPongVR-1.0.0-pico-$BUILD_MODE.apk}"

[[ "$OUTPUT_NAME" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*\.apk$ ]] \
    || die "output name must be a plain .apk filename without directories"

# Resolve paths supplied as arguments or environment values.
absolute_path() {
    local value="$1"
    if [[ "$value" == /* ]]; then
        printf '%s\n' "$value"
    else
        printf '%s\n' "$ROOT/$value"
    fi
}
[[ -n "$GODOT" ]] && GODOT="$(absolute_path "$GODOT")"
[[ -n "$JAVA_HOME_ARG" ]] && JAVA_HOME_ARG="$(absolute_path "$JAVA_HOME_ARG")"
[[ -n "$ANDROID_SDK" ]] && ANDROID_SDK="$(absolute_path "$ANDROID_SDK")"
[[ -n "$ANDROID_NDK" ]] && ANDROID_NDK="$(absolute_path "$ANDROID_NDK")"
[[ -n "$APKTOOL_JAR" ]] && APKTOOL_JAR="$(absolute_path "$APKTOOL_JAR")"
[[ -n "$PICO_LOADER" ]] && PICO_LOADER="$(absolute_path "$PICO_LOADER")"

# Prefer a project-local Rust toolchain when available. This keeps Android
# cross-builds reproducible on hosts whose ~/.rustup is not writable.
for cargo_candidate in "$ROOT"/.rustup-home/toolchains/*/bin/cargo; do
    if [[ -x "$cargo_candidate" ]]; then
        export PATH="$(dirname "$cargo_candidate"):$PATH"
        export RUSTUP_HOME="${RUSTUP_HOME:-$ROOT/.rustup-home}"
        break
    fi
done
export CARGO_HOME="${CARGO_HOME:-$ROOT/.cargo-cache}"

# Locate Godot.
if [[ -z "$GODOT" ]]; then
    for candidate in "$ROOT/.tools/godot/Godot_v4.7.2-stable_linux.x86_64" "$ROOT/.tools/godot/godot"; do
        if [[ -x "$candidate" ]]; then GODOT="$candidate"; break; fi
    done
fi
if [[ -z "$GODOT" ]]; then
    GODOT="$(command -v godot || true)"
fi
[[ -n "$GODOT" && -x "$GODOT" ]] || die "Godot 4.7.2 executable not found; pass --godot PATH"

# Locate a JDK/JBR. Android Gradle is not used, but Godot's APK signing and
# apktool/apksigner need a full Java runtime.
if [[ -z "$JAVA_HOME_ARG" ]]; then
    for candidate in \
        "$ROOT/.tools/jbr" \
        "$HOME/Applications/AndroidStudio/jbr" \
        "/opt/android-studio/jbr" \
        "/usr/local/android-studio/jbr"; do
        if [[ -x "$candidate/bin/java" ]]; then JAVA_HOME_ARG="$candidate"; break; fi
    done
fi
if [[ -z "$JAVA_HOME_ARG" ]] && command -v java >/dev/null 2>&1; then
    JAVA_HOME_ARG="$(dirname "$(dirname "$(readlink -f "$(command -v java)")")")"
fi
[[ -n "$JAVA_HOME_ARG" && -x "$JAVA_HOME_ARG/bin/java" ]] \
    || die "JDK/JBR not found; pass --java-home PATH or set JAVA_HOME"
export JAVA_HOME="$JAVA_HOME_ARG"
export PATH="$JAVA_HOME/bin:$PATH"

[[ -d "$ANDROID_SDK" ]] || die "Android SDK not found: $ANDROID_SDK"
BUILD_TOOLS="$ANDROID_SDK/build-tools/$BUILD_TOOLS_VERSION"
if [[ ! -x "$BUILD_TOOLS/zipalign" || ! -x "$BUILD_TOOLS/apksigner" ]]; then
    BUILD_TOOLS="$(find "$ANDROID_SDK/build-tools" -mindepth 1 -maxdepth 1 -type d 2>/dev/null | sort -V | tail -1 || true)"
fi
[[ -n "$BUILD_TOOLS" && -x "$BUILD_TOOLS/zipalign" && -x "$BUILD_TOOLS/apksigner" ]] \
    || die "Android build-tools not found under $ANDROID_SDK/build-tools"

if [[ -z "$ANDROID_NDK" ]]; then
    ANDROID_NDK="$(find "$ANDROID_SDK/ndk" -mindepth 1 -maxdepth 1 -type d 2>/dev/null | sort -V | tail -1 || true)"
fi
[[ -n "$ANDROID_NDK" && -d "$ANDROID_NDK/toolchains/llvm" ]] \
    || die "Android NDK r27+ not found; pass --android-ndk PATH or set ANDROID_NDK_HOME"

if [[ -z "$APKTOOL_JAR" ]]; then
    for candidate in "$ROOT/.tools/apktool/apktool.jar" "$ROOT/.tools/apktool.jar"; do
        if [[ -f "$candidate" ]]; then APKTOOL_JAR="$candidate"; break; fi
    done
fi
[[ -f "$APKTOOL_JAR" ]] || die "apktool jar not found; put apktool_3.0.3.jar at .tools/apktool/apktool.jar or pass --apktool PATH"
[[ -f "$PICO_LOADER" ]] || die "PICO OpenXR loader not found: $PICO_LOADER"

# Godot export templates: accept the standard user-data location, then make
# the project-local .tools path point at the same files.
GODOT_VERSION="$("$GODOT" --version 2>/dev/null | head -1 | sed -E 's/^([0-9]+\.[0-9]+\.[0-9]+\.(stable|rc[0-9]*|beta[0-9]*|dev[0-9]*)).*/\1/')"
[[ -n "$GODOT_VERSION" ]] || die "could not determine Godot version from '$GODOT --version'"
TEMPLATE_DIR="${XDG_DATA_HOME:-$HOME/.local/share}/godot/export_templates/$GODOT_VERSION"
if [[ ! -f "$TEMPLATE_DIR/android_release.apk" ]]; then
    if [[ -f "$ROOT/.tools/export_templates/android_release.apk" ]]; then
        TEMPLATE_DIR="$ROOT/.tools/export_templates"
    else
        for candidate in "$HOME/.local/share/godot/export_templates"/*; do
            if [[ -f "$candidate/android_release.apk" ]]; then TEMPLATE_DIR="$candidate"; break; fi
        done
    fi
fi
[[ -f "$TEMPLATE_DIR/android_release.apk" ]] \
    || die "Godot Android export template not found for $GODOT_VERSION; install matching export templates and put android_release.apk in ~/.local/share/godot/export_templates/$GODOT_VERSION/"
mkdir -p "$ROOT/.tools/export_templates"
if [[ "$TEMPLATE_DIR" != "$ROOT/.tools/export_templates" ]]; then
    ln -sfn "$TEMPLATE_DIR/android_release.apk" "$ROOT/.tools/export_templates/android_release.apk"
    if [[ -f "$TEMPLATE_DIR/android_debug.apk" ]]; then
        ln -sfn "$TEMPLATE_DIR/android_debug.apk" "$ROOT/.tools/export_templates/android_debug.apk"
    fi
fi

# Read the local signing properties. The Windows build often stores a
# C:\... path; map that to the same basename under build/keystore on Linux.
PROPS="$ROOT/build/keystore/keystore.properties"
[[ -f "$PROPS" ]] || die "signing properties not found: $PROPS"
prop() {
    awk -F= -v key="$1" '$1 == key { sub(/^[^=]*=/, ""); print; exit }' "$PROPS" | tr -d '\r'
}
STORE_FILE="$(prop storeFile)"
STORE_PASSWORD="$(prop storePassword)"
KEY_ALIAS="$(prop keyAlias)"
KEY_PASSWORD="$(prop keyPassword)"
[[ -n "$STORE_FILE" ]] || die "storeFile missing from $PROPS"
[[ -n "$STORE_PASSWORD" ]] || die "storePassword missing from $PROPS"
[[ -n "$KEY_ALIAS" ]] || die "keyAlias missing from $PROPS"
[[ -n "$KEY_PASSWORD" ]] || KEY_PASSWORD="$STORE_PASSWORD"
if [[ "$STORE_FILE" == *\\* ]]; then STORE_FILE="${STORE_FILE//\\//}"; fi
if [[ "$STORE_FILE" =~ ^[A-Za-z]:/ ]]; then
    STORE_FILE="$ROOT/build/keystore/$(basename "$STORE_FILE")"
elif [[ "$STORE_FILE" != /* ]]; then
    STORE_FILE="$ROOT/$STORE_FILE"
fi
if [[ ! -f "$STORE_FILE" ]]; then
    candidate="$ROOT/build/keystore/$(basename "$STORE_FILE")"
    if [[ -f "$candidate" ]]; then STORE_FILE="$candidate"; fi
fi
[[ -f "$STORE_FILE" ]] || die "release keystore not found: $STORE_FILE"

# A tiny local editor settings file is enough; Godot fills in the remaining
# defaults. Keep all generated editor state in the project directory.
CONFIG_HOME="$ROOT/.godot_localappdata"
DATA_HOME="$ROOT/.godot_appdata"
CACHE_HOME="$ROOT/.godot_cache"
mkdir -p "$CONFIG_HOME/godot" "$DATA_HOME/godot/keystores" "$DATA_HOME/godot/export_templates" "$CACHE_HOME"
SETTINGS="$CONFIG_HOME/godot/editor_settings-4.7.tres"
DEBUG_KEYSTORE="$DATA_HOME/godot/keystores/debug.keystore"
python3 - "$SETTINGS" "$ANDROID_SDK" "$JAVA_HOME" "$DEBUG_KEYSTORE" <<'PY'
from pathlib import Path
import re
import sys

settings = Path(sys.argv[1])
sdk, java_home, debug_keystore = sys.argv[2:5]
if settings.exists():
    text = settings.read_text(encoding="utf-8")
else:
    text = '[gd_resource type="EditorSettings" format=3]\n\n[resource]\n'
updates = {
    "export/android/android_sdk_path": sdk,
    "export/android/java_sdk_path": java_home,
    "export/android/debug_keystore": debug_keystore,
}
for key, value in updates.items():
    line = f'{key} = "{value}"'
    pattern = re.compile(rf"^{re.escape(key)} = .*$", re.MULTILINE)
    if pattern.search(text):
        text = pattern.sub(line, text)
    else:
        text = text.replace("[resource]\n", f"[resource]\n{line}\n", 1)
settings.write_text(text, encoding="utf-8")
PY
if [[ ! -f "$DEBUG_KEYSTORE" && -f "$HOME/.android/debug.keystore" ]]; then
    cp "$HOME/.android/debug.keystore" "$DEBUG_KEYSTORE"
fi
rm -rf -- "$DATA_HOME/godot/export_templates/$GODOT_VERSION"
ln -sfn "$TEMPLATE_DIR" "$DATA_HOME/godot/export_templates/$GODOT_VERSION"
# A stale extension_list entry pointing into build/ makes Godot try to load
# the decoded copy of the APK as an extension. It is a generated cache file.
if [[ -f "$ROOT/.godot/extension_list.cfg" ]]; then
    python3 - "$ROOT/.godot/extension_list.cfg" <<'PY'
from pathlib import Path
import sys
path = Path(sys.argv[1])
lines = [line for line in path.read_text(encoding="utf-8").splitlines()
         if not line.startswith("res://build/") and not line.startswith("res://dist/")]
path.write_text("\n".join(lines) + ("\n" if lines else ""), encoding="utf-8")
PY
fi

# Verify the Rust target before invoking Cargo. The Python wrapper selects the
# NDK linker and compiler; this preflight gives a clearer failure on a fresh
# machine than a linker error from Cargo.
RUST_TARGET_LIBDIR="$(rustc --print target-libdir --target aarch64-linux-android 2>/dev/null || true)"
if [[ -z "$RUST_TARGET_LIBDIR" || ! -d "$RUST_TARGET_LIBDIR" ]]; then
    die "Rust target aarch64-linux-android is missing; run: rustup target add aarch64-linux-android --toolchain 1.94.0"
fi
command -v cargo >/dev/null 2>&1 || die "cargo not found in PATH"

# Build the native GDExtensions. --test only runs the host core tests; it does
# not run the full Godot suite, so the APK build remains reasonably fast.
if [[ "$SKIP_HOST_BUILD" -eq 0 ]]; then
    HOST_ARCH="$(uname -m)"
    case "$HOST_ARCH" in
        x86_64|amd64) HOST_ARCH=x86_64 ;;
        aarch64|arm64) HOST_ARCH=arm64 ;;
        *) die "unsupported Linux host architecture: $HOST_ARCH" ;;
    esac
    "$PYTHON" scripts/build_native_physics.py linux --arch "$HOST_ARCH" --test
fi
"$PYTHON" scripts/build_native_physics.py android --arch arm64 --ndk "$ANDROID_NDK"

BUILD_DIR="$ROOT/build"
DIST_DIR="$ROOT/dist"
BASE_APK="$BUILD_DIR/PingPongVR-base-$BUILD_MODE.apk"
APKTOOL_DIR="$BUILD_DIR/apktool-pico-$BUILD_MODE"
UNSIGNED_APK="$BUILD_DIR/PingPongVR-pico-$BUILD_MODE-unsigned.apk"
ALIGNED_APK="$BUILD_DIR/PingPongVR-pico-$BUILD_MODE-aligned.apk"
FINAL_APK="$DIST_DIR/$OUTPUT_NAME"
mkdir -p "$BUILD_DIR" "$DIST_DIR"
# These directories contain generated APK copies; a .gdignore prevents Godot
# from importing the decoded .gdextension as a second project extension.
touch "$BUILD_DIR/.gdignore" "$DIST_DIR/.gdignore"
rm -f "$BASE_APK"

export XDG_CONFIG_HOME="$CONFIG_HOME"
export XDG_DATA_HOME="$DATA_HOME"
export XDG_CACHE_HOME="$CACHE_HOME"
export GODOT_ANDROID_KEYSTORE_RELEASE_PATH="$STORE_FILE"
export GODOT_ANDROID_KEYSTORE_RELEASE_USER="$KEY_ALIAS"
export GODOT_ANDROID_KEYSTORE_RELEASE_PASSWORD="$STORE_PASSWORD"
export JAVA_HOME
export PATH="$JAVA_HOME/bin:$PATH"

"$GODOT" --headless --xr-mode off --editor --import --path "$ROOT"
"$GODOT" --headless --xr-mode off --path "$ROOT" --script res://tools/export_api_symbols.gd -- "$BUILD_DIR/engine-api-symbols.json"
STAGE_DIR="$BUILD_DIR/apk-stage-$BUILD_MODE"
"$PYTHON" tools/apk_build_policy.py prepare --stage "$STAGE_DIR" --mode "$BUILD_MODE" --symbols "$BUILD_DIR/engine-api-symbols.json"
if [[ "$DIAGNOSTICS" -eq 0 ]]; then
    "$ANDROID_NDK/toolchains/llvm/prebuilt/linux-x86_64/bin/llvm-strip" --strip-unneeded "$STAGE_DIR/addons/pingpong_physics/bin/libpingpong_godot.android.arm64.so"
fi
"$GODOT" --headless --xr-mode off --editor --import --path "$STAGE_DIR"
"$GODOT" --headless --xr-mode off --path "$STAGE_DIR" --export-release "Android" "$BASE_APK"
[[ -f "$BASE_APK" ]] || die "Godot did not produce the base APK"

APKTOOL_HOME="$ROOT/.tools/apktool-home"
mkdir -p "$APKTOOL_HOME"
export JAVA_TOOL_OPTIONS="-Duser.home=$APKTOOL_HOME"
rm -rf -- "$APKTOOL_DIR"
"$JAVA_HOME/bin/java" -jar "$APKTOOL_JAR" d -f -s -o "$APKTOOL_DIR" "$BASE_APK"

"$PYTHON" tools/apk_build_policy.py patch --decoded "$APKTOOL_DIR" --mode "$BUILD_MODE"
mkdir -p "$APKTOOL_DIR/lib/arm64-v8a"
cp "$PICO_LOADER" "$APKTOOL_DIR/lib/arm64-v8a/libopenxr_loader.so"

if [[ "$KEEP_OPTIONAL_LINEAR_ATLASES" -eq 0 ]]; then
    find "$APKTOOL_DIR/assets/.godot/imported" -maxdepth 1 -name 'cycles_*.exr-*.ctex' -delete 2>/dev/null || true
fi

"$JAVA_HOME/bin/java" -jar "$APKTOOL_JAR" b -f -o "$UNSIGNED_APK" "$APKTOOL_DIR"
ALIGN_INPUT="$UNSIGNED_APK"
if [[ "$DIAGNOSTICS" -eq 0 ]]; then
    ALIGN_INPUT="$BUILD_DIR/PingPongVR-pico-release-compressed.apk"
    "$PYTHON" tools/apk_build_policy.py compress "$UNSIGNED_APK" "$ALIGN_INPUT"
fi
"$BUILD_TOOLS/zipalign" -p -f 4 "$ALIGN_INPUT" "$ALIGNED_APK"
"$BUILD_TOOLS/apksigner" sign --verbose \
    --ks "$STORE_FILE" --ks-pass "pass:$STORE_PASSWORD" \
    --ks-key-alias "$KEY_ALIAS" --key-pass "pass:$KEY_PASSWORD" \
    --out "$FINAL_APK" "$ALIGNED_APK"
"$BUILD_TOOLS/apksigner" verify --verbose "$FINAL_APK"

(
    cd "$DIST_DIR"
    sha256sum "$OUTPUT_NAME" | tee "$OUTPUT_NAME.sha256"
)

printf '\nBuilt: %s\n' "$FINAL_APK"
printf 'SHA-256: '
awk '{print $1}' "$FINAL_APK.sha256"
printf 'Size: '
du -h "$FINAL_APK" | cut -f1
