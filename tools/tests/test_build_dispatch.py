import importlib.util
from pathlib import Path
import unittest
from unittest.mock import patch

spec = importlib.util.spec_from_file_location("build", Path(__file__).resolve().parents[1] / "build.py")
build = importlib.util.module_from_spec(spec)
spec.loader.exec_module(build)


class DispatchTests(unittest.TestCase):
    def test_native_dispatch(self):
        self.assertEqual(build.build_command("Linux", "/godot"), ["bash", "tools/build_linux_playtest.sh"])
        self.assertEqual(build.build_command("Darwin", "/godot"), ["bash", "tools/build_macos_playtest.sh"])

    def test_windows_uses_existing_builder(self):
        self.assertEqual(build.build_command("Windows", "Godot.exe", "ISCC.exe")[1:],
                         ["tools/build_playtest.py", "--godot", "Godot.exe", "--iscc", "ISCC.exe"])

    def test_rejects_bad_options(self):
        for system in ("FreeBSD", "Linux", "Darwin"):
            with self.assertRaises(ValueError):
                build.build_command(system, "godot", "iscc")

    def test_engine_version_gate(self):
        for version in ("4.7.stable.official", "4.7.2.stable.official"):
            self.assertIsNotNone(build.SUPPORTED.match(version))
        for version in ("4.8.stable.official", "4.7.beta1", "4.7.20.stable"):
            self.assertIsNone(build.SUPPORTED.match(version))

    def test_templates_follow_engine_version(self):
        with patch.dict(build.os.environ, {"XDG_DATA_HOME": "/staged/cache"}):
            self.assertEqual(str(build.template_file("Linux", "/fake/godot", "4.7.2.stable.official")),
                             "/staged/cache/godot/export_templates/4.7.2.stable/linux_release.x86_64")

    def test_missing_lfs_can_not_proceed(self):
        with patch.object(build, "capture", side_effect=["git-lfs/3", "abc - assets/media/a.ogv"]):
            with self.assertRaisesRegex(ValueError, "git lfs pull"):
                build.check_lfs()



if __name__ == "__main__":
    unittest.main()
