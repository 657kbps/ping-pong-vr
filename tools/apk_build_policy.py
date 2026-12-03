#!/usr/bin/env python3
"""Prepare isolated APK exports and apply the common Windows/Linux policy."""
import argparse
import copy
import hashlib
import json
from pathlib import Path
import re
import shutil
import struct
import zipfile
import xml.etree.ElementTree as ET

ROOT = Path(__file__).resolve().parents[1]
PACKAGES = {"release": "com.miragevr.tt", "diagnostics": "com.miragevr.debug_tt"}
ANDROID = "{http://schemas.android.com/apk/res/android}"
# Tokenize strings/comments first, so code changes never touch data or paths.
TOKENS = re.compile(r'(?P<string>"""[\s\S]*?"""|\'\'\'[\s\S]*?\'\'\'|"(?:\\.|[^"\\])*"|\'(?:\\.|[^\'\\])*\')|(?P<comment>\#[^\n]*)|(?P<identifier>\b[A-Za-z_]\w*\b)')
CALLBACKS = {"_init", "_static_init", "_notification", "_iter_init", "_iter_next", "_iter_get"}


def setting(text, section, key, value):
    header = f"[{section}]"
    if header not in text:
        text += f"\n{header}\n"
    start = text.index(header) + len(header)
    end = text.find("\n[", start)
    if end < 0:
        end = len(text)
    block = text[start:end]
    line = f"{key}={value}"
    pattern = rf"^{re.escape(key)}=.*$"
    block = re.sub(pattern, lambda _: line, block, flags=re.M) if re.search(pattern, block, re.M) else block + "\n" + line + "\n"
    return text[:start] + block + text[end:]


def obfuscate(stage, engine_names):
    scripts = list((stage / "scripts").rglob("*.gd")) + list((stage / "tests").rglob("*.gd"))
    sources = {p: p.read_text(encoding="utf-8") for p in scripts}
    reserved = set(engine_names) | CALLBACKS
    declared = set()
    for text in sources.values():
        code = TOKENS.sub(lambda m: " " * len(m[0]) if m.lastgroup in {"string", "comment"} else m[0], text)
        declared.update(re.findall(r"\b(?:var|const|func|signal|for)\s+(_[A-Za-z]\w*)", code))
        for token in TOKENS.finditer(text):
            if token.lastgroup == "string":
                # Protect reflection calls, dynamic properties and named callables.
                reserved.update(re.findall(r"\b_[A-Za-z]\w*\b", token[0]))
    # Serialized resources and shaders are external interfaces too.
    for directory in ("scenes", "shaders", "assets"):
        for path in (stage / directory).rglob("*"):
            if path.suffix in {".tscn", ".tres", ".gdshader", ".gdshaderinc"}:
                reserved.update(re.findall(r"\b_[A-Za-z]\w*\b", path.read_text(encoding="utf-8")))
    identifiers = set(re.findall(r"\b[A-Za-z_]\w*\b", "\n".join(sources.values())))
    mapping = {}
    for name in sorted(declared - reserved):
        replacement = "_" + hashlib.sha256(("pingpong-apk-v1:" + name).encode()).hexdigest()[:12]
        if replacement in identifiers:
            raise ValueError(f"Obfuscation identifier collision: {replacement}")
        mapping[name] = replacement
    for path, text in sources.items():
        def transform(token):
            if token.lastgroup == "comment":
                return ""
            if token.lastgroup == "identifier":
                return mapping.get(token[0], token[0])
            return token[0]
        path.write_text(TOKENS.sub(transform, text), encoding="utf-8")
    # Never export this reverse map. build/ is explicitly excluded from exports.
    report = stage.parent / "release-obfuscation-map.json"
    report.write_text(json.dumps({"identifiers": mapping, "count": len(mapping)}, indent=2) + "\n", encoding="utf-8")
    if len(mapping) < 100:
        raise ValueError("Unexpectedly few obfuscated identifiers; refusing release export")
    print(f"Obfuscated {len(mapping)} private identifiers; source map: {report}")


def prepare(stage, mode, symbols):
    expected = ROOT / "build" / f"apk-stage-{mode}"
    if stage.resolve() != expected.resolve() or stage.is_symlink():
        raise ValueError(f"Unexpected staging target: {stage.resolve()}")
    if stage.exists():
        print(f"Replace generated staging project: {stage.resolve()}")
        shutil.rmtree(stage)
    stage.mkdir(parents=True)
    ignore = shutil.ignore_patterns("results", "__pycache__", "*.pyc")
    for name in ("assets", "scenes", "shaders", "physics_profiles", "addons", "scripts", "tests", "tools"):
        shutil.copytree(ROOT / name, stage / name, ignore=ignore)
    for name in ("project.godot", "export_presets.cfg", "icon.svg", "icon.svg.import"):
        if (ROOT / name).exists():
            shutil.copy2(ROOT / name, stage / name)
    # Reuse imported resources, but keep a separate writable editor/export cache.
    cache = stage / ".godot"
    cache.mkdir()
    for name in ("imported", "global_script_class_cache.cfg", "uid_cache.bin", "extension_list.cfg"):
        source = ROOT / ".godot" / name
        if source.is_dir():
            shutil.copytree(source, cache / name)
        elif source.is_file():
            shutil.copy2(source, cache / name)
    project = (stage / "project.godot").read_text(encoding="utf-8")
    project = setting(project, "application", "config/diagnostics", str(mode == "diagnostics").lower())
    project = setting(project, "application", "config/android_package", json.dumps(PACKAGES[mode]))
    project = setting(project, "debug", "file_logging/enable_file_logging", str(mode == "diagnostics").lower())
    (stage / "project.godot").write_text(project, encoding="utf-8")
    preset = (stage / "export_presets.cfg").read_text(encoding="utf-8")
    preset = setting(preset, "preset.0.options", "package/unique_name", json.dumps(PACKAGES[mode]))
    preset = setting(preset, "preset.0.options", "package/name", json.dumps("Ping Pong VR Debug" if mode == "diagnostics" else "Ping Pong VR"))
    template_dir = ROOT / ".tools" / "export_templates"
    release_template = template_dir / "android_release.apk"
    debug_template = template_dir / "android_debug.apk"
    if not debug_template.exists():
        debug_template = release_template
    preset = setting(preset, "preset.0.options", "custom_template/release", json.dumps(release_template.resolve().as_posix()))
    preset = setting(preset, "preset.0.options", "custom_template/debug", json.dumps(debug_template.resolve().as_posix()))
    preset = setting(preset, "preset.0", "script_export_mode", "2")
    (stage / "export_presets.cfg").write_text(preset, encoding="utf-8")
    if mode == "release":
        obfuscate(stage, json.loads(symbols.read_text(encoding="utf-8")))
    print(f"Prepared {mode}: {stage} ({PACKAGES[mode]})")


def read_arguments(raw):
    count = struct.unpack_from("<I", raw)[0]
    arguments, offset = [], 4
    for _ in range(count):
        length = struct.unpack_from("<I", raw, offset)[0]
        offset += 4
        if offset + length > len(raw):
            raise ValueError("Truncated Godot APK command line")
        arguments.append(raw[offset:offset + length].decode("utf-8"))
        offset += length
    if offset != len(raw):
        raise ValueError("Trailing Godot APK command-line data")
    return arguments


def patch(decoded, mode):
    path = decoded / "AndroidManifest.xml"
    ET.register_namespace("android", ANDROID[1:-1])
    tree = ET.parse(path)
    manifest = tree.getroot()
    old = manifest.attrib["package"]
    package = PACKAGES[mode]
    manifest.set("package", package)
    for element in manifest.iter():
        for key, value in list(element.attrib.items()):
            if old in value:
                element.set(key, value.replace(old, package))
    app = manifest.find("application")
    app.set(ANDROID + "debuggable", str(mode == "diagnostics").lower())
    # Compressed native libraries are extracted once by the Android installer.
    app.set(ANDROID + "extractNativeLibs", "true")
    if mode == "release":
        for element in list(app.findall("profileable")):
            app.remove(element)
    metadata = {element.get(ANDROID + "name") for element in app.findall("meta-data")}
    for name, value in {"pvr.app.type": "vr", "pvr.sdk.version": "Godot OpenXR 4.7.2", "pxr.sdk.version_code": "5110"}.items():
        if name not in metadata:
            ET.SubElement(app, "meta-data", {ANDROID + "name": name, ANDROID + "value": value})
    tree.write(path, encoding="utf-8", xml_declaration=True)
    path = decoded / "assets" / "_cl_"
    args = read_arguments(path.read_bytes())
    split = args.index("--") if "--" in args else len(args)
    engine, user = args[:split], args[split + 1:]
    if mode == "diagnostics":
        engine += ["--log-file", f"/sdcard/Android/data/{package}/files/godot-diagnostic.log"]
        user += ["--device-diagnostics", "--debug-log", "--physics-telemetry"]
    else:
        if any(arg in args for arg in ("--debug-log", "--device-diagnostics", "--physics-telemetry", "--remote-debug", "--log-file")):
            raise ValueError("Release preset contains diagnostic arguments")
        engine += ["--quiet"]
        user += ["--no-debug-log"]
    encoded = [arg.encode("utf-8") for arg in engine + ["--"] + user]
    path.write_bytes(struct.pack("<I", len(encoded)) + b"".join(struct.pack("<I", len(arg)) + arg for arg in encoded))
    print(f"APK {mode}: {package}; arguments: {engine + ['--'] + user}")


def compress(source, target):
    if source.resolve() == target.resolve():
        raise ValueError("ZIP input and output must differ")
    with zipfile.ZipFile(source) as original, zipfile.ZipFile(target, "w", compression=zipfile.ZIP_DEFLATED, compresslevel=9, allowZip64=False) as output:
        for stored_info in original.infolist():
            info = copy.copy(stored_info)
            if info.filename.startswith("META-INF/") and info.filename.endswith((".RSA", ".SF", ".MF")):
                continue
            info.compress_type = zipfile.ZIP_STORED if info.filename == "resources.arsc" else zipfile.ZIP_DEFLATED
            info._compresslevel = 9
            with original.open(info.filename) as src, output.open(info, "w") as dst:
                shutil.copyfileobj(src, dst, 1024 * 1024)
    print(f"Release ZIP compression: {source.stat().st_size} -> {target.stat().st_size} bytes before alignment/signing")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    sub = parser.add_subparsers(dest="action", required=True)
    stage = sub.add_parser("prepare")
    stage.add_argument("--stage", type=Path, required=True)
    stage.add_argument("--symbols", type=Path, required=True)
    stage.add_argument("--mode", choices=PACKAGES, required=True)
    patcher = sub.add_parser("patch")
    patcher.add_argument("--decoded", type=Path, required=True)
    patcher.add_argument("--mode", choices=PACKAGES, required=True)
    zipper = sub.add_parser("compress")
    zipper.add_argument("source", type=Path)
    zipper.add_argument("target", type=Path)
    args = parser.parse_args()
    if args.action == "prepare":
        prepare(args.stage, args.mode, args.symbols)
    elif args.action == "patch":
        patch(args.decoded, args.mode)
    else:
        compress(args.source, args.target)


if __name__ == "__main__":
    main()
