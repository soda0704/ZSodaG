import importlib.util
from pathlib import Path
import unittest
from unittest.mock import patch

spec = importlib.util.spec_from_file_location("network_log", Path(__file__).with_name("network_log.py"))
network_log = importlib.util.module_from_spec(spec)
spec.loader.exec_module(network_log)


class NetworkLogTests(unittest.TestCase):
    duplicate = "ERROR: Object 'Terrain3DRegion' already has member 'duplicate'."

    def test_only_known_bindings_are_classified(self):
        fatal = [
            "ERROR: Object 'Terrain3DRegion' already has member 'unexpected'.",
            "ERROR: real failure",
            "SCRIPT ERROR: invalid input",
            "FAIL host disconnected",
        ]
        lines = ["Godot Engine v4.8.stable.steam", self.duplicate, *fatal]
        with patch("builtins.print") as report:
            result = network_log.gameplay_log("\r\n".join(lines))
        report.assert_called_once()
        self.assertEqual(result.splitlines(), [lines[0], *fatal])

    def test_different_engine_or_missing_banner_keeps_errors(self):
        for banner in ("Godot Engine v4.7.2.stable", "Godot Engine v4.8.beta", ""):
            raw = banner + "\n" + self.duplicate
            self.assertEqual(network_log.gameplay_log(raw), raw)
