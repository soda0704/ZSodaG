import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import time
import unittest
from unittest.mock import patch

from tools import build, launcher_desktop as desktop


class DesktopEntryTests(unittest.TestCase):
    def test_mac_app_bundle_with_spaces(self):
        executable = "/Applications/Godot 4.7.app/Contents/MacOS/Godot"
        with patch.object(shutil, "which", return_value=executable) as lookup:
            self.assertEqual(build.resolve_executable("/Applications/Godot 4.7.app"), Path(executable).resolve())
            lookup.assert_called_once_with(os.path.join("/Applications/Godot 4.7.app", "Contents/MacOS/Godot"))

    def test_editor_precedence_and_linux_alias(self):
        with patch.dict(os.environ, {"GODOT": "other", "GODOT_PLAYTEST": "legacy", "GODOT_RELEASE": "pinned"}):
            self.assertEqual(build.default_editor(), "pinned")
        with patch.dict(os.environ, {}, clear=True), patch.object(shutil, "which", side_effect=[None, "/opt/godot4"]):
            self.assertEqual(build.default_editor(), "/opt/godot4")

    def test_ignore_unfinished_and_other_packages(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            for name in ("linux/one", "linux/two.pending", "macos/three"):
                path = root / "build/packages" / name
                path.mkdir(parents=True)
                (path / "BUILD-INFO.txt").touch()
            self.assertEqual(desktop.latest_package(root, "linux").name, "one")
            self.assertIsNone(desktop.latest_package(root, "linux-macos"))

    @unittest.skipUnless(shutil.which("bash") and os.name == "posix", "Requires Bash on a Unix host")
    def test_entry_points_from_another_directory(self):
        for name in ("northern_lab.command", "northern_lab.sh"):
            result = subprocess.run(["bash", build.ROOT / name, "--help"], cwd=build.ROOT.parent,
                                    capture_output=True, timeout=20, text=True)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertIn("linux-macos", result.stdout)


class DesktopWindowTests(unittest.TestCase):
    def setUp(self):
        try:
            import tkinter as tk
        except ImportError:
            self.skipTest("Tk is unavailable")
        try:
            self.window = tk.Tk()
        except tk.TclError as error:
            self.skipTest(str(error))
        self.window.withdraw()
        self.addCleanup(self.window.destroy)
        directory = tempfile.TemporaryDirectory(prefix="NorthernLab desktop ")
        self.addCleanup(directory.cleanup)
        self.root = Path(directory.name)
        (self.root / "tools").mkdir()
        (self.root / "tools/launcher_package.py").write_text(
            """import sys, time
from pathlib import Path
arg = lambda flag: sys.argv[sys.argv.index(flag) + 1]
session = Path(arg("--session"))
target = arg("--target")
print("run", target, flush=True)
if target == "linux":
    for n in range(500):
        if (session / "cancel.flag").exists():
            sys.exit(1)
        time.sleep(0.01)
    sys.exit(2)
result = Path(arg("--root")) / "build/packages" / target / session.name
result.mkdir(parents=True)
(result / "BUILD-INFO.txt").touch()
""", encoding="utf-8")

    def wait(self, app):
        deadline = time.monotonic() + 10
        while app.worker is not None and time.monotonic() < deadline:
            self.window.update()
            time.sleep(.02)
        self.assertIsNone(app.worker, "Worker failed to finish")

    def test_mac_window_idle_then_shared_export(self):
        app = desktop.DesktopLauncher(self.window, "Darwin", self.root)
        self.assertEqual(app.target, "macos")
        self.assertIsNone(app.worker)
        app.editor.set(sys.executable)
        app.option.invoke()
        self.assertEqual(app.target, "linux-macos")
        app.action.invoke()
        self.wait(app)
        self.assertEqual(str(app.folder["state"]), "normal")
        self.assertIn("run linux-macos", app.log.get("1.0", "end"))
        self.assertEqual(app.saved_editor.read_text(encoding="utf-8"), sys.executable)

    def test_linux_cancel_and_retry(self):
        app = desktop.DesktopLauncher(self.window, "Linux", self.root)
        self.assertEqual(app.target, "linux")
        app.editor.set(sys.executable)
        app.action.invoke()
        app.action.invoke()
        self.wait(app)
        self.assertIn("отменена", app.status.get())
        self.assertEqual(str(app.action["state"]), "normal")
        app.option.invoke()
        app.action.invoke()
        self.wait(app)
        self.assertIn("Готово", app.status.get())
