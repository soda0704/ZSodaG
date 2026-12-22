"""Run with python tools/tests/build_playtest_provenance_test.py (no engine required)."""
import importlib.util
import json
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch
import zipfile


spec = importlib.util.spec_from_file_location("build_playtest", Path(__file__).parents[1] / "build_playtest.py")
build = importlib.util.module_from_spec(spec)
spec.loader.exec_module(build)


class Provenance(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.payload = self.root / "build/windows-playtest"
        self.payload.mkdir(parents=True)
        (self.root / "tools/.local").mkdir(parents=True)
        for file in build.RUNTIME_FILES:
            (self.payload / file).write_text(file)
        root = patch.object(build, "ROOT", self.root)
        root.start()
        self.addCleanup(root.stop)
        self.docs = build.distribution_sources()
        for source in self.docs.values():
            source.parent.mkdir(parents=True, exist_ok=True)
            source.write_text("original")
        self.record = {
            "schema": build.AUDIT_SCHEMA,
            "runtime": build.runtime_manifest(self.payload),
            "documents": {name: build.digest(path) for name, path in self.docs.items()},
            "provenance": {"version": "1.00", "network_identity": "original-network", "revision": "old-sha"},
        }
        build.write_json_atomic(self.payload / ".audited.json", self.record)

    def cli(self, *args):
        with patch.object(sys, "argv", ["build_playtest.py", *args]):
            build.main()

    def fake_installer(self, args, name, timeout):
        self.assertEqual(name, "installer")
        params = dict(arg[2:].split("=", 1) for arg in args if arg.startswith("/D"))
        (Path(params["OutputDir"]) / (params["PackageName"] + "-Setup.exe")).write_text("dummy")

    def test_package_only_keeps_export_provenance(self):
        (self.root / "project.godot").write_text('config/version="9.99"')
        (self.root / "network_build.cfg").write_text('identity="different"')
        with patch.object(build, "run", side_effect=self.fake_installer):
            self.cli("--package-only")
        (archive,) = (self.root / "build/distribution").glob("*.zip")
        self.assertIn("1.00", archive.name)
        with zipfile.ZipFile(archive) as zipped:
            info = json.loads(zipped.read("NorthernLab Playtest/BUILD_INFO.json"))
            self.assertEqual(info["network_identity"], "original-network")
            self.assertEqual(info["provenance"]["revision"], "old-sha")
            self.assertTrue(set(build.RUNTIME_FILES) <= set(info["files"]))

    def test_fresh_export_writes_audit_and_both_deliverables(self):
        for file in build.RUNTIME_FILES:
            (self.payload / file).unlink()
        (self.payload / ".audited.json").unlink()
        (self.root / "project.godot").write_text('config/version="1.12"')
        (self.root / "game_actions_480.vdf").write_text("new input manifest")

        def fake_process(args, name, timeout=300):
            if name == "identity":
                (self.root / "network_build.cfg").write_text('identity="from-export"')
            elif name == "export":
                self.assertEqual(args[-2], "Windows Playtest")
                for file in build.RUNTIME_FILES:
                    if file not in ("game_actions_480.vdf", "steam_appid.txt"):
                        (self.payload / file).write_text(f"exported {file}")
            elif name == "installer":
                self.fake_installer(args, name, timeout)

        checkouts = {
            ("git", "rev-parse", "HEAD"): "b123-new-sha",
            ("git", "--no-optional-locks", "status", "--porcelain"): b"",
        }

        def fake_output(args, **kwargs):
            if args[-1] == "--version":
                return "4.7.2.stable"
            return checkouts[tuple(args)]

        with patch.object(build, "run", side_effect=fake_process) as run:
            with patch.object(build.subprocess, "check_output", side_effect=fake_output):
                self.cli()
            self.assertEqual(
                [call.args[1] for call in run.call_args_list],
                ["import", "loading-plan", "resources", "identity", "export",
                 "package-audit", "graphical-audit", "release-startup", "installer"],
            )

        audited = build.read_record(self.payload / ".audited.json")
        self.assertEqual(build.read_record(self.payload / ".candidate.json"), audited)
        self.assertEqual(audited["runtime"], build.runtime_manifest(self.payload))
        self.assertEqual(audited["documents"], {name: build.digest(path) for name, path in self.docs.items()})
        self.assertEqual(audited["provenance"]["revision"], "b123-new-sha")
        self.assertEqual(audited["provenance"]["network_identity"], "from-export")
        output = self.root / "build/distribution"
        (archive,) = output.glob("*.zip")
        (setup,) = output.glob("*-Setup.exe")
        self.assertIn("1.12", setup.name)
        with zipfile.ZipFile(archive) as zipped:
            info = json.loads(zipped.read("NorthernLab Playtest/BUILD_INFO.json"))
            for name, digest in audited["runtime"].items():
                self.assertEqual(info["files"][name], digest)
            self.assertEqual(info["provenance"], audited["provenance"])

    def test_runtime_tamper_fails_before_packaging(self):
        for file in build.RUNTIME_FILES:
            with self.subTest(file=file):
                path = self.payload / file
                original = path.read_bytes()
                path.write_bytes(b"tamper")
                with patch.object(build, "run") as run:
                    with self.assertRaisesRegex(RuntimeError, "audited runtime"):
                        self.cli("--package-only")
                    run.assert_not_called()
                path.write_bytes(original)

    def test_license_tamper(self):
        self.docs["Licenses/godot_license.txt"].write_text("different")
        with patch.object(build, "run") as run:
            with self.assertRaisesRegex(RuntimeError, "Distribution document changed"):
                self.cli("--package-only")
            run.assert_not_called()

    def test_verify_existing_without_provenance_fails_closed(self):
        with patch.object(build, "run") as run:
            with self.assertRaisesRegex(RuntimeError, "rebuild the candidate"):
                self.cli("--verify-existing")
            run.assert_not_called()

    def test_failed_reaudit_invalidates_old_marker(self):
        build.write_json_atomic(self.payload / ".candidate.json", self.record)
        with patch.object(build, "run", side_effect=RuntimeError("test failed")):
            with self.assertRaisesRegex(RuntimeError, "test failed"):
                self.cli("--verify-existing")
        self.assertFalse((self.payload / ".audited.json").exists())


if __name__ == "__main__":
    unittest.main()
