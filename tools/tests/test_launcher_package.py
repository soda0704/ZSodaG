import importlib.util
import os
from pathlib import Path
import stat
import struct
import subprocess
import tarfile
import tempfile
import unittest
from unittest.mock import patch
from xml.etree import ElementTree

ROOT = Path(__file__).resolve().parents[2]
spec = importlib.util.spec_from_file_location("launcher_package", ROOT / "tools/launcher_package.py")
builder = importlib.util.module_from_spec(spec)
spec.loader.exec_module(builder)


class LauncherTests(unittest.TestCase):
    def test_existing_wpf_contains_four_targets(self):
        source = (ROOT / "tools/northernlab_launcher.ps1").read_text(encoding="utf-8-sig")
        node = ElementTree.fromstring(source.split("$xaml = @'\n", 1)[1].split("\n'@", 1)[0])
        box = next(item for item in node.iter() if item.attrib.get("{http://schemas.microsoft.com/winfx/2006/xaml}Name") == "BuildTargetBox")
        self.assertEqual(box.attrib["SelectedIndex"], "0")
        self.assertEqual([item.attrib["Tag"] for item in box], ["dev", "windows", "linux", "macos"])
        self.assertIn("$window.Add_ContentRendered({\n    Invoke-LauncherBuild", source)
        self.assertIn("Start-NorthernLab $script:launcherSettings", source)
        self.assertIn("Invoke-LauncherBuild -Target ([string]$buildTargetBox.SelectedItem.Tag)", source)

    def test_accepts_universal_mach_o_and_rejects_thin(self):
        mixed = struct.pack(">II", 0xCAFEBABE, 2)
        mixed += struct.pack(">IIIII", 0x01000007, 0, 0, 0, 0)
        mixed += struct.pack(">IIIII", 0x0100000C, 0, 0, 0, 0)
        builder.check_mach_o(mixed)
        with self.assertRaises(ValueError):
            builder.check_mach_o(struct.pack(">II", 0xFEEDFACF, 1))

    def test_linux_build_pipeline_packages_mode_bits(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            session = root / "logs/session1"
            work = session / "source"
            (work / "tools/distribution").mkdir(parents=True)
            for name in ("godot_license.txt", "godot_copyright.txt"):
                (work / "tools/distribution" / name).write_bytes(b"notice")
            godot = root / "Godot.exe"

            def fake_run(argv, folder, cancel, label):
                if "--export-release" in argv:
                    output = Path(argv[-1]).parent
                    for name in builder.LINUX_FILES:
                        data = b"\x7fELF\x02" + b"\0" * 13 + b"\x3e\0"
                        (output / name).write_bytes(data)

            with patch.object(builder, "snapshot"), patch.object(builder, "run", side_effect=fake_run):
                builder.build_from_snapshot("linux", root, godot, session, "4.7.stable", session/"cancel.flag", work)
            output = root / "build/playtest-packages/linux/session1"
            package = output / "NorthernLab-Linux-x86_64.tar.gz"
            with tarfile.open(package) as archive:
                self.assertEqual(archive.getmember("NorthernLab/Play-Offline.sh").mode, 0o755)
                self.assertEqual(archive.getmember("NorthernLab/NorthernLab.x86_64").mode, 0o755)
                self.assertNotIn(b"\r\n", archive.extractfile("NorthernLab/Play-Offline.sh").read())
                self.assertTrue(all(f"NorthernLab/{name}" in archive.getnames() for name in builder.LINUX_FILES))
            self.assertTrue(package.with_suffix(".gz.sha256").is_file())

    def test_preserves_uncommitted_source_without_mutating_checkout(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            subprocess.run(["git", "init", "-q", root], check=True)
            (root / "level.tscn").write_text("uncommitted")
            output = root / "outside/snapshot"
            builder.snapshot(root, output, root / "absent")
            self.assertEqual((output / "level.tscn").read_text(), "uncommitted")
            self.assertEqual((root / "level.tscn").read_text(), "uncommitted")


if __name__ == "__main__":
    unittest.main()
