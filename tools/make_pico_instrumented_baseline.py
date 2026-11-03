#!/usr/bin/env python3
"""Add only the current performance probe to an otherwise byte-identical old APK.

Godot's sparse pack index also records each resource's size and MD5. Replacing a
ZIP entry without updating that index truncates longer scripts at runtime.
Local signing properties are reused without printing passwords.
"""
from __future__ import annotations

import argparse
import hashlib
import os
from pathlib import Path
import struct
import subprocess
import tempfile
from zipfile import ZipFile

ROOT = Path(__file__).resolve().parents[1]
REPLACEMENTS = {"assets/scripts/performance_probe.gdc", "assets/scripts/performance_probe.gd.remap"}
INDEX = "assets/assets.sparsepck"


def signature(name: str) -> bool:
    return name.startswith("META-INF/") and (
        name.endswith((".SF", ".RSA", ".DSA", ".EC")) or name == "META-INF/MANIFEST.MF")


def patch_record(index: bytearray, name: str, before: bytes, after: bytes) -> None:
    path = name.removeprefix("assets/").encode()
    if index.count(path) != 1:
        raise ValueError(f"Expected one sparse record for {name}")
    start = index.index(path)
    width = struct.unpack_from("<I", index, start - 4)[0]
    if index[start:start + width].rstrip(b"\0") != path:
        raise ValueError(f"Invalid sparse record path for {name}")
    size_at = start + width + 8
    hash_at = size_at + 8
    if (struct.unpack_from("<Q", index, size_at)[0] != len(before)
            or index[hash_at:hash_at + 16] != hashlib.md5(before).digest()):
        raise ValueError(f"Original sparse metadata disagrees with {name}")
    struct.pack_into("<Q", index, size_at, len(after))
    index[hash_at:hash_at + 16] = hashlib.md5(after).digest()


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--base", required=True, type=Path)
    parser.add_argument("--probe-apk", required=True, type=Path)
    parser.add_argument("--out", required=True, type=Path)
    parser.add_argument("--build-tools", type=Path,
                        default=Path.home() / "Android/Sdk/build-tools/36.0.0")
    parser.add_argument("--java-home", type=Path,
                        default=Path(os.environ.get("JAVA_HOME", str(Path.home() / "Applications/AndroidStudio/jbr"))))
    args = parser.parse_args()
    output = args.out.resolve()
    if output.exists():
        raise FileExistsError(f"Refusing to overwrite {output}")
    properties = dict(line.split("=", 1) for line in
                      (ROOT / "build/keystore/keystore.properties").read_text().splitlines()
                      if "=" in line and not line.startswith("#"))
    store = Path(properties["storeFile"].replace("\\", "/"))
    if not store.is_absolute():
        store = ROOT / store
    if not store.is_file():
        store = ROOT / "build/keystore" / store.name
    if not store.is_file():
        raise FileNotFoundError("Release keystore is unavailable")
    env = os.environ.copy()
    env["JAVA_HOME"] = str(args.java_home)
    env["PATH"] = str(args.java_home / "bin") + os.pathsep + env["PATH"]
    env["PICO_STORE_PASS"] = properties["storePassword"]
    env["PICO_KEY_PASS"] = properties.get("keyPassword") or properties["storePassword"]
    output.parent.mkdir(parents=True, exist_ok=True)
    build = (ROOT / "build").resolve()
    with tempfile.TemporaryDirectory(prefix="comparison-", dir=build) as directory:
        temporary = Path(directory).resolve()
        assert temporary.parent == build and temporary.name.startswith("comparison-")
        unsigned, aligned = temporary / "unsigned.apk", temporary / "aligned.apk"
        with ZipFile(args.base) as old, ZipFile(args.probe_apk) as new, ZipFile(unsigned, "w") as out:
            index = bytearray(old.read(INDEX))
            if index[:8] != b"GDPC\x04\x00\x00\x00":
                raise ValueError("This utility expects Godot sparse pack version 4")
            for name in REPLACEMENTS:
                patch_record(index, name, old.read(name), new.read(name))
            for info in old.infolist():
                if not signature(info.filename):
                    data = (bytes(index) if info.filename == INDEX else
                            new.read(info.filename) if info.filename in REPLACEMENTS else old.read(info.filename))
                    out.writestr(info, data)
        subprocess.run([str(args.build_tools / "zipalign"), "-p", "-f", "4", str(unsigned), str(aligned)], check=True, env=env)
        subprocess.run([str(args.build_tools / "apksigner"), "sign", "--ks", str(store),
                        "--ks-pass", "env:PICO_STORE_PASS", "--ks-key-alias", properties["keyAlias"],
                        "--key-pass", "env:PICO_KEY_PASS", "--out", str(output), str(aligned)], check=True, env=env)
    subprocess.run([str(args.build_tools / "apksigner"), "verify", str(output)], check=True, env=env)
    with ZipFile(args.base) as old, ZipFile(output) as result:
        unchanged = [name for name in old.namelist()
                     if not signature(name) and name not in REPLACEMENTS | {INDEX}]
        for name in unchanged:
            if hashlib.sha256(old.read(name)).digest() != hashlib.sha256(result.read(name)).digest():
                raise ValueError(f"Unexpected payload change: {name}")
        print(f"Verified {len(unchanged)} unchanged payload entries; probe and sparse size/hash metadata only")
    with output.open("rb") as file:
        print("SHA256", hashlib.file_digest(file, "sha256").hexdigest(), output)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
