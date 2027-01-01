import tempfile
import unittest
from pathlib import Path

from tools.tests.native_export import setting, verify_log


class NativeExportTests(unittest.TestCase):
    def test_require_menu_frame_after_startup(self):
        markers = ["PASS calibration", "PASS menu", "PASS rendered"]
        log = "PASS calibration\nPASS menu\nPASS rendered menu on Linux\n"
        verify_log(log, markers)
        for invalid in [log.split("PASS rendered")[0], log + "ERROR: missing file",
                        log + "SCRIPT ERROR: load failed", log + "SHADER ERROR: unavailable", log + "FAIL missing font"]:
            with self.assertRaises(RuntimeError):
                verify_log(invalid, markers)

    def test_require_exact_candidate_metadata(self):
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / "project.godot"
            path.write_text('config_version=5\nconfig/version="1.00"\n', encoding="utf-8")
            self.assertEqual(setting(path, "config/version"), "1.00")
            with self.assertRaises(RuntimeError):
                setting(path, "identity")
