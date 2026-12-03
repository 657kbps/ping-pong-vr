#!/usr/bin/env python3
"""Regression checks for APK identity, quiet defaults and lossless compression."""
import importlib.util
from pathlib import Path
import struct
import tempfile
import unittest
import xml.etree.ElementTree as ET
import zipfile

ROOT = Path(__file__).resolve().parents[1]
spec = importlib.util.spec_from_file_location("apk_build_policy", ROOT / "tools/apk_build_policy.py")
policy = importlib.util.module_from_spec(spec)
spec.loader.exec_module(policy)


class ApkPolicyTests(unittest.TestCase):
    def make_decoded(self, directory):
        path = Path(directory)
        (path / "assets").mkdir()
        (path / "AndroidManifest.xml").write_text('<manifest xmlns:android="http://schemas.android.com/apk/res/android" package="com.miragevr.tt"><application android:extractNativeLibs="true"><profileable android:shell="true"/><provider android:authorities="com.miragevr.tt.fileprovider"/></application></manifest>')
        args = ["--xr_mode_openxr", "--fullscreen"]
        (path / "assets/_cl_").write_bytes(struct.pack("<I", len(args)) + b"".join(struct.pack("<I", len(a)) + a.encode() for a in args))
        return path

    def test_debug_package_keeps_logs_in_its_own_android_sandbox(self):
        with tempfile.TemporaryDirectory() as directory:
            path = self.make_decoded(directory)
            policy.patch(path, "diagnostics")
            manifest = ET.parse(path / "AndroidManifest.xml").getroot()
            self.assertEqual(manifest.get("package"), "com.miragevr.debug_tt")
            app = manifest.find("application")
            self.assertEqual(app.get(policy.ANDROID + "debuggable"), "true")
            self.assertEqual(app.find("provider").get(policy.ANDROID + "authorities"), "com.miragevr.debug_tt.fileprovider")
            args = policy.read_arguments((path / "assets/_cl_").read_bytes())
            self.assertIn("/sdcard/Android/data/com.miragevr.debug_tt/files/godot-diagnostic.log", args)
            self.assertIn("--physics-telemetry", args)
            self.assertIn("--device-diagnostics", args)
            self.assertNotIn("--quiet", args)

    def test_default_release_retains_errors_without_enabling_diagnostic_work(self):
        with tempfile.TemporaryDirectory() as directory:
            path = self.make_decoded(directory)
            policy.patch(path, "release")
            manifest = ET.parse(path / "AndroidManifest.xml").getroot()
            app = manifest.find("application")
            self.assertEqual(manifest.get("package"), "com.miragevr.tt")
            self.assertEqual(app.get(policy.ANDROID + "debuggable"), "false")
            self.assertIsNone(app.find("profileable"))
            self.assertEqual(app.get(policy.ANDROID + "extractNativeLibs"), "true")
            args = policy.read_arguments((path / "assets/_cl_").read_bytes())
            self.assertIn("--quiet", args)
            self.assertIn("--no-debug-log", args)
            self.assertNotIn("--log-file", args)
            self.assertNotIn("--physics-telemetry", args)

    def test_release_refuses_accidentally_inherited_diagnostic_flags(self):
        with tempfile.TemporaryDirectory() as directory:
            path = self.make_decoded(directory)
            arg = b"--physics-telemetry"
            (path / "assets/_cl_").write_bytes(struct.pack("<II", 1, len(arg)) + arg)
            with self.assertRaisesRegex(ValueError, "diagnostic arguments"):
                policy.patch(path, "release")

    def test_zip_compression_is_lossless_and_preserves_android_resource_mapping(self):
        with tempfile.TemporaryDirectory() as directory:
            source, target = Path(directory) / "source.apk", Path(directory) / "result.apk"
            payload = bytes(range(256)) * 4096
            with zipfile.ZipFile(source, "w") as archive:
                archive.writestr("lib/arm64-v8a/libtest.so", payload)
                archive.writestr("assets/texture.ctex", payload)
                archive.writestr("resources.arsc", b"resource-table")
            policy.compress(source, target)
            with zipfile.ZipFile(target) as archive:
                self.assertIsNone(archive.testzip())
                self.assertEqual(archive.read("assets/texture.ctex"), payload)
                self.assertEqual(archive.read("lib/arm64-v8a/libtest.so"), payload)
                self.assertEqual(archive.getinfo("resources.arsc").compress_type, zipfile.ZIP_STORED)
                self.assertEqual(archive.getinfo("lib/arm64-v8a/libtest.so").compress_type, zipfile.ZIP_DEFLATED)
            self.assertLess(target.stat().st_size, source.stat().st_size / 4)

    def test_android_export_enables_udp_internet_access(self):
        text = (ROOT / "export_presets.cfg").read_text()
        self.assertIn("permissions/internet=true", text)
        self.assertIn("permissions/record_audio=true", text)

    def test_godot_settings_patch_does_not_cross_section_boundaries(self):
        text = '[application]\nconfig/name="VR"\n[debug]\nconfig/name="other"\n'
        changed = policy.setting(text, "application", "config/name", '"Debug"')
        self.assertIn('[application]\nconfig/name="Debug"', changed)
        self.assertIn('[debug]\nconfig/name="other"', changed)

    def test_obfuscation_preserves_callbacks_reflection_strings_and_external_interfaces(self):
        with tempfile.TemporaryDirectory() as directory:
            stage = Path(directory) / "stage"
            for name in ("scripts", "tests", "assets", "shaders", "scenes"):
                (stage / name).mkdir(parents=True)
            # Include a realistic private surface plus a native virtual callback,
            # reflected method and serialized field that must retain their names.
            text = '\n'.join(f'var _state_{i} := {i}' for i in range(120))
            text += '\nfunc _physics_process(_delta):\n\t_state_0 += 1\n\tcall_deferred("_finish")\nfunc _finish():\n\tpass\nvar _serialized := 1\nvar _shader_uniform := 2\n'
            source = stage / "scripts" / "sample.gd"
            source.write_text(text)
            (stage / "shaders" / "test.gdshader").write_text('uniform float _shader_uniform;')
            (stage / "scenes" / "sample.tscn").write_text('_serialized = 4')
            policy.obfuscate(stage, ["_physics_process"])
            result = source.read_text()
            self.assertNotIn("_state_0", result)
            self.assertIn("func _physics_process", result)
            self.assertIn('call_deferred("_finish")', result)
            self.assertIn("func _finish", result)
            self.assertIn("var _serialized", result)
            self.assertIn("var _shader_uniform", result)
            mapping = __import__("json").loads((stage.parent / "release-obfuscation-map.json").read_text())["identifiers"]
            self.assertEqual(result.count(mapping["_state_0"]), 2)

    def test_obfuscation_includes_nested_script_subdirectories(self):
        with tempfile.TemporaryDirectory() as directory:
            stage = Path(directory) / "stage"
            for name in ("scripts/online", "tests", "assets", "shaders", "scenes"):
                (stage / name).mkdir(parents=True)
            text = "\n".join(f"var _state_{i} := {i}" for i in range(120))
            (stage / "scripts" / "paddle.gd").write_text(text + "\nvar _shared_private := 7\n")
            nested = stage / "scripts" / "online" / "nested.gd"
            nested.write_text("func check(p):\n\treturn p._shared_private\n")
            policy.obfuscate(stage, [])
            mapping = __import__("json").loads((stage.parent / "release-obfuscation-map.json").read_text())["identifiers"]
            self.assertIn("_shared_private", mapping)
            self.assertIn(mapping["_shared_private"], nested.read_text())

    def test_pico_online_deploy_helper_writes_relay_endpoint_only(self):
        deploy_spec = importlib.util.spec_from_file_location("deploy_pico_online", ROOT / "tools/deploy_pico_online.py")
        deploy = importlib.util.module_from_spec(deploy_spec)
        deploy_spec.loader.exec_module(deploy)
        with self.assertRaisesRegex(ValueError, "--relay is required"):
            deploy.push_to_device(relay="   ", dry_run=True)
        summary = deploy.push_to_device(
            relay="192.168.1.10:31234",
            package_mode="both",
            dry_run=True,
        )
        self.assertEqual(summary["packages"], ["com.miragevr.tt", "com.miragevr.debug_tt"])
        self.assertEqual(summary["payload"], {"relay": "192.168.1.10:31234"})
        self.assertNotIn("cert", summary["commands"][1][-1])


if __name__ == "__main__":
    unittest.main()
