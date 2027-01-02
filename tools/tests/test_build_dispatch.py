import importlib.util
from pathlib import Path
import unittest
from unittest.mock import patch

spec = importlib.util.spec_from_file_location("build", Path(__file__).resolve().parents[1] / "build.py")
build = importlib.util.module_from_spec(spec)
spec.loader.exec_module(build)


class DispatchTests(unittest.TestCase):
    def test_native_dispatch(self):
        for host, name in (("Windows", "windows"), ("Linux", "linux"), ("Darwin", "macos")):
            self.assertEqual(build.select_target(host, None, None), name)
            self.assertEqual(build.select_target(host, "linux-macos", None), "linux-macos")

    def test_rejects_bad_options(self):
        for host, target, iscc in (("FreeBSD", None, None), ("Linux", "windows", None),
                                   ("Windows", "linux", "iscc"), ("Darwin", None, "iscc")):
            with self.assertRaises(ValueError):
                build.select_target(host, target, iscc)

    def test_engine_version_gate(self):
        for version in ("4.7.stable", "4.7.2.stable.steam", "4.8.beta1", "4.8.1.stable", "4.80.stable", "4.9.stable"):
            with patch.object(build.package.subprocess, "check_output", return_value=version):
                with self.assertRaisesRegex(RuntimeError, "require Godot"):
                    build.package.native_template(Path("godot"), "linux")

    def test_pair_checks_both_templates_in_the_actual_editor_directory(self):
        import tempfile
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            (root / "_sc_").touch()
            directory = root / "editor_data/export_templates/4.8.stable"
            directory.mkdir(parents=True)
            for version in ("4.8.stable", "4.8.stable.official.6b1d9928d", "4.8.stable.steam.6b1d9928d"):
                (directory / "version.txt").write_text("4.8.stable\n")
                (directory / "linux_release.x86_64").write_bytes(b"linux")
                (directory / "macos.zip").write_bytes(b"")
                with patch.object(build.package.subprocess, "check_output", return_value=version):
                    with self.assertRaisesRegex(RuntimeError, "macos.zip"):
                        build.package.native_template(root / "godot", "linux-macos")
                    (directory / "macos.zip").write_bytes(b"mac")
                    self.assertEqual(build.package.native_template(root / "godot", "linux-macos"), version)
                    (directory / "version.txt").write_text("4.7.stable")
                    with self.assertRaisesRegex(RuntimeError, "version mismatch"):
                        build.package.native_template(root / "godot", "linux-macos")


if __name__ == "__main__":
    unittest.main()
