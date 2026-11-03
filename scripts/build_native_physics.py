#!/usr/bin/env python3
"""Build the pinned Rust GDExtension using only Python + Cargo (+ Android NDK)."""
import argparse
import os
from pathlib import Path
import platform
import shutil
import subprocess

ROOT = Path(__file__).resolve().parents[1]
TARGETS = {
    ("linux", "x86_64"): ("x86_64-unknown-linux-gnu", "libpingpong_godot.so", "libpingpong_godot.linux.x86_64.so"),
    ("linux", "arm64"): ("aarch64-unknown-linux-gnu", "libpingpong_godot.so", "libpingpong_godot.linux.arm64.so"),
    ("windows", "x86_64"): ("x86_64-pc-windows-msvc", "pingpong_godot.dll", "pingpong_godot.windows.x86_64.dll"),
    ("android", "arm64"): ("aarch64-linux-android", "libpingpong_godot.so", "libpingpong_godot.android.arm64.so"),
    ("android", "x86_64"): ("x86_64-linux-android", "libpingpong_godot.so", "libpingpong_godot.android.x86_64.so"),
}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    host = "windows" if os.name == "nt" else platform.system().lower()
    parser.add_argument("platform", nargs="?", choices=("linux", "windows", "android"), default=host)
    parser.add_argument("--arch", choices=("x86_64", "arm64"), default="arm64" if platform.machine().lower() in ("aarch64", "arm64") else "x86_64")
    parser.add_argument("--debug", action="store_true", help="Build with Cargo's dev profile")
    parser.add_argument("--test", action="store_true", help="Run host core tests before compiling")
    parser.add_argument("--ndk", type=Path, help="Android NDK r27+ directory; defaults to ANDROID_NDK_HOME/ROOT")
    parser.add_argument("--android-api", type=int, default=26)
    parser.add_argument("--target", help="Override the Rust target (e.g. x86_64-pc-windows-gnu for MinGW)")
    args = parser.parse_args()
    key = (args.platform, args.arch)
    if key not in TARGETS:
        parser.error("Unsupported platform/architecture pair")
    target, source, dest = TARGETS[key]
    target = args.target or target
    env = os.environ.copy()
    env.setdefault("CARGO_HOME", str(ROOT / ".cargo-cache"))
    env.setdefault("CARGO_TARGET_DIR", str(ROOT / "rust" / "target"))
    if args.platform == "android":
        ndk_path = args.ndk or os.getenv("ANDROID_NDK_HOME") or os.getenv("ANDROID_NDK_ROOT")
        if not ndk_path:
            parser.error("Android requires --ndk or ANDROID_NDK_HOME")
        tag = {"Linux": "linux-x86_64", "Darwin": "darwin-x86_64", "Windows": "windows-x86_64"}[platform.system()]
        tools = Path(ndk_path) / "toolchains" / "llvm" / "prebuilt" / tag / "bin"
        clang_target = "aarch64-linux-android" if args.arch == "arm64" else "x86_64-linux-android"
        clang = tools / f"{clang_target}{args.android_api}-clang{'.cmd' if os.name == 'nt' else ''}"
        if not clang.is_file():
            parser.error(f"NDK compiler does not exist: {clang}")
        env[f"CARGO_TARGET_{target.upper().replace('-', '_')}_LINKER"] = str(clang)
        env[f"CC_{target.replace('-', '_')}"] = str(clang)
        env[f"AR_{target.replace('-', '_')}"] = str(tools / ("llvm-ar.exe" if os.name == "nt" else "llvm-ar"))
    cargo = shutil.which("cargo")
    if not cargo:
        parser.error("Cargo is required; install Rust 1.94.0 via rustup")
    def run(*arguments):
        subprocess.run([cargo, *arguments], cwd=ROOT / "rust", env=env, check=True)
    if args.test:
        run("test", "--locked", "-p", "pingpong_core")
    command = ["build", "--locked", "-p", "pingpong_godot", "--target", target]
    if not args.debug:
        command.append("--release")
    run(*command)
    artifact = Path(env["CARGO_TARGET_DIR"]) / target / ("debug" if args.debug else "release") / source
    output = ROOT / "addons" / "pingpong_physics" / "bin" / dest
    output.parent.mkdir(parents=True, exist_ok=True)
    # Publish a new inode so running Linux Godot instances retain their mapped
    # library intact. Windows reports a locked DLL rather than truncating it.
    temporary = output.with_name(f"{output.name}.tmp-{os.getpid()}")
    shutil.copy2(artifact, temporary)
    os.replace(temporary, output)
    print(f"Native physics ready: {output}")


if __name__ == "__main__":
    main()
