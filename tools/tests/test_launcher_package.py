import importlib.util
import hashlib
import plistlib
import re
import os
from pathlib import Path
import stat
import struct
import subprocess
import tarfile
import tempfile
import sys
import zipfile
import unittest
from unittest.mock import patch
from xml.etree import ElementTree

ROOT = Path(__file__).resolve().parents[2]
spec = importlib.util.spec_from_file_location("launcher_package", ROOT / "tools/launcher_package.py")
builder = importlib.util.module_from_spec(spec)
spec.loader.exec_module(builder)


class LauncherTests(unittest.TestCase):
    def test_one_export_preset_per_platform(self):
        config = (ROOT / "export_presets.cfg").read_text(encoding="utf-8")
        self.assertEqual(re.findall(r'^name="([^"]+)"', config, re.M), list(builder.TARGETS.values()))
        self.assertEqual(re.findall(r'^\[preset\.(\d+)\]$', config, re.M), ["0", "1", "2"])
        self.assertNotIn("playtest", config.lower())
        self.assertIn('"--export-release", "Windows"', (ROOT / "tools/package_windows.py").read_text(encoding="utf-8"))

    def test_every_dynamic_preparation_stage_exists(self):
        for stage in builder.STAGES:
            self.assertTrue((ROOT / "tools" / f"{stage}.gd").is_file(), stage)

    def test_release_builder_starts_in_isolated_python(self):
        result = subprocess.run(
            [sys.executable, "-I", "-B", str(ROOT / "tools/package_windows.py"), "--help"],
            capture_output=True, text=True, timeout=15,
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("--package-only", result.stdout)

    def test_windows_candidate_binds_every_runtime_file_and_build_metadata(self):
        spec = importlib.util.spec_from_file_location("package_windows", ROOT / "tools/package_windows.py")
        module = importlib.util.module_from_spec(spec)
        with patch.dict(sys.modules, {"launcher_package": builder}):
            spec.loader.exec_module(module)
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            module.ROOT = root
            cfg = root / "network_build.cfg"
            cfg.write_text('identity="' + "a" * 64 + '"')
            self.assertEqual(len(module.RUNTIME_FILES), 6)
            for name in module.RUNTIME_FILES:
                (root / name).write_bytes(b"original")
            expected = module.payload_identity(root, "1.00")
            for name in module.RUNTIME_FILES:
                (root / name).write_bytes(b"changed")
                self.assertNotEqual(module.payload_identity(root, "1.00"), expected)
                (root / name).write_bytes(b"original")
            self.assertNotEqual(module.payload_identity(root, "1.01"), expected)
            cfg.write_text('identity="' + "b" * 64 + '"')
            self.assertNotEqual(module.payload_identity(root, "1.00"), expected)

    def test_mac_archive_includes_notices_and_skips_unrelated_files(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            archive = root / "game.zip"
            (root / "Licenses").mkdir()
            (root / "Licenses/attribution.md").write_text("credit")
            (root / "unrelated.txt").write_text("skip")
            with zipfile.ZipFile(archive, "w") as z:
                z.writestr("NorthernLab.app/Contents/Info.plist", b"fixture")
            builder.append_mac_notices(archive, root)
            with zipfile.ZipFile(archive) as z:
                self.assertEqual(z.read("Licenses/attribution.md"), b"credit")
                self.assertNotIn("unrelated.txt", z.namelist())

    def test_wpf_opens_without_building_and_supports_the_pair(self):
        source = (ROOT / "tools/northernlab_launcher.ps1").read_text(encoding="utf-8-sig")
        node = ElementTree.fromstring(source.split("$xaml = @'\n", 1)[1].split("\n'@", 1)[0])
        box = next(item for item in node.iter() if item.attrib.get("{http://schemas.microsoft.com/winfx/2006/xaml}Name") == "BuildTargetBox")
        self.assertEqual(box.attrib["SelectedIndex"], "0")
        self.assertEqual([item.attrib["Tag"] for item in box], ["dev", "linux-macos"])
        self.assertIn('x:Name="WindowsPackageBox"', source)
        self.assertNotIn("$window.Add_ContentRendered(", source)
        self.assertIn("Start-NorthernLab $script:launcherSettings", source)
        self.assertIn("Invoke-LauncherBuild -Target (Get-BuildTarget)", source)

    def test_accepts_universal_mach_o_and_rejects_thin(self):
        mixed = struct.pack(">II", 0xCAFEBABE, 2)
        mixed += struct.pack(">IIIII", 0x01000007, 0, 0, 0, 0)
        mixed += struct.pack(">IIIII", 0x0100000C, 0, 0, 0, 0)
        builder.check_mach_o(mixed)
        with self.assertRaises(ValueError):
            builder.check_mach_o(struct.pack(">II", 0xFEEDFACF, 1))

    @patch.object(builder.platform, "system", return_value="Windows")
    def test_pair_shares_preparation_and_publishes_two_validated_archives(self, host):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            session = root / "logs/session1"
            work = session / "source"
            (work / "tools/distribution").mkdir(parents=True)
            for name in ("godot_license.txt", "godot_copyright.txt"):
                (work / "tools/distribution" / name).write_bytes(b"notice")
            (work / "assets/models").mkdir(parents=True)
            (work / "assets/models/attribution.md").write_bytes(b"credit")
            godot = root / "Godot.exe"

            def fake_run(argv, folder, cancel, label):
                if "Linux" in argv:
                    output = Path(argv[-1]).parent
                    for name in builder.LINUX_FILES:
                        data = b"\x7fELF\x02\x01" + b"\0" * 12 + b"\x3e\0"
                        (output / name).write_bytes(data)
                if "macOS" in argv:
                    binary = struct.pack(">II", 0xCAFEBABE, 2) + b"".join(
                        struct.pack(">IIIII", arch, 0, 0, 0, 0) for arch in (0x01000007, 0x0100000C))
                    prefix = "NorthernLab.app/Contents/"
                    with zipfile.ZipFile(argv[-1], "w") as archive:
                        archive.writestr(prefix + "Info.plist", plistlib.dumps({"CFBundleExecutable": "game"}))
                        exe = zipfile.ZipInfo(prefix + "MacOS/game")
                        exe.external_attr = 0o100755 << 16
                        archive.writestr(exe, binary)
                        archive.writestr(prefix + "Resources/game.pck", b"pack")
                        for lib in ("libsteam_api.dylib", "libgodotsteam.macos.template_release.dylib",
                                    "libterrain.macos.release.framework/libterrain.macos.release"):
                            archive.writestr(prefix + "Frameworks/" + lib, binary)

            with patch.object(builder, "snapshot") as copy, patch.object(builder, "run", side_effect=fake_run) as run:
                builder.build_from_snapshot("linux-macos", root, godot, session, "4.7.stable", session/"cancel.flag", work)
            copy.assert_called_once()
            self.assertEqual([call.args[-1] for call in run.call_args_list],
                             ["Importing resources", *builder.STAGES, "Exporting Linux", "Exporting macOS"])
            output = root / "build/packages/linux-macos/session1"
            mac = output / "NorthernLab-macOS-Universal.zip"
            builder.validate_mac(mac)
            package = output / "NorthernLab-Linux-x86_64.tar.gz"
            with tarfile.open(package) as archive:
                self.assertEqual(archive.extractfile("NorthernLab/Licenses/assets/models/attribution.md").read(), b"credit")
                self.assertEqual(archive.getmember("NorthernLab/Play-Offline.sh").mode, 0o755)
                self.assertEqual(archive.getmember("NorthernLab/NorthernLab.x86_64").mode, 0o755)
                self.assertNotIn(b"\r\n", archive.extractfile("NorthernLab/Play-Offline.sh").read())
                self.assertTrue(all(f"NorthernLab/{name}" in archive.getnames() for name in builder.LINUX_FILES))
                for line in archive.extractfile("NorthernLab/SHA256SUMS").read().decode().splitlines():
                    digest, path = line.split("  ./", 1)
                    data = archive.extractfile("NorthernLab/" + path).read()
                    self.assertEqual(hashlib.sha256(data).hexdigest(), digest)
            for file in (package, mac):
                digest = hashlib.sha256(file.read_bytes()).hexdigest()
                self.assertEqual(file.with_suffix(file.suffix + ".sha256").read_text().strip(), f"{digest}  {file.name}")

    def test_second_export_failure_does_not_publish_a_partial_pair(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            work = root / "copy"
            work.mkdir()
            with patch.object(builder, "snapshot"), patch.object(builder, "prepare"), \
                    patch.object(builder, "export_desktop", side_effect=[([], "ok"), RuntimeError("mac failed")]):
                with self.assertRaisesRegex(RuntimeError, "mac failed"):
                    builder.build_from_snapshot("linux-macos", root, "godot", root/"session", "4.7.stable", root/"cancel.flag", work)
            self.assertFalse((root / "build/packages").exists())

    def test_native_checks_require_clean_startup_log_and_isolated_profile(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            export = root / "NorthernLab.x86_64"
            export.touch()
            def smoke(argv, **kwargs):
                log = argv[argv.index("--log-file") + 1]
                self.assertIn("--offline-demo", argv)
                self.assertIn("--startup-check", argv)
                self.assertEqual(Path(kwargs["env"]["HOME"]), log.parent)
                log.write_text(result, encoding="utf-8")
            with patch.object(builder.platform, "system", return_value="Linux"), \
                    patch.object(builder.platform, "machine", return_value="x86_64"), \
                    patch.object(subprocess, "run", side_effect=smoke):
                result = "PASS packaged executable started\n"
                self.assertEqual(builder.check_native_start("linux", export, root/"cancel.flag"), "startup passed")
                result += "SCRIPT ERROR: startup failed\n"
                with self.assertRaisesRegex(RuntimeError, "Native startup failed"):
                    builder.check_native_start("linux", export, root/"cancel.flag")

    def test_cancel_before_preflight_and_during_archive_read(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            flag = root / "cancel.flag"
            flag.touch()
            with self.assertRaisesRegex(RuntimeError, "cancelled"):
                builder.build("linux-macos", root, root/"missing-editor", root)
            with flag.open("rb") as stream, self.assertRaisesRegex(RuntimeError, "cancelled"):
                builder.ArchiveReader(stream, flag).read(32)
            self.assertFalse((root / "build").exists())

    def test_preserves_uncommitted_source_without_mutating_checkout(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            subprocess.run(["git", "init", "-q", root], check=True)
            (root / "scenes").mkdir()
            (root / "scenes/level.tscn").write_text("uncommitted")
            (root / "docs").mkdir()
            (root / "docs/large.bin").write_bytes(b"documentation")
            output = root / "outside/snapshot"
            builder.snapshot(root, output, root / "absent")
            self.assertFalse((output / "docs").exists())
            self.assertEqual((output / "scenes/level.tscn").read_text(), "uncommitted")
            self.assertEqual((root / "scenes/level.tscn").read_text(), "uncommitted")
            (root / "assets").mkdir()
            (root / "assets/video.ogv").write_bytes(b"version https://git-lfs.github.com/spec/v1\n")
            with self.assertRaisesRegex(RuntimeError, "Git LFS content missing"):
                builder.snapshot(root, output, root / "absent")


if __name__ == "__main__":
    unittest.main()
