"""Check the committed desktop runtime dependencies without executing a foreign binary."""
import importlib.util
import json
from pathlib import Path
import struct
import unittest
from urllib.parse import unquote

ROOT = Path(__file__).resolve().parents[2]
spec = importlib.util.spec_from_file_location("launcher_package", ROOT / "tools/launcher_package.py")
builder = importlib.util.module_from_spec(spec)
spec.loader.exec_module(builder)


class ProjectLayoutTests(unittest.TestCase):
    def test_engine_and_terrain_versions(self):
        project = (ROOT / "project.godot").read_text(encoding="utf-8")
        self.assertIn('config/features=PackedStringArray("4.8", "Forward Plus")', project)
        terrain = (ROOT / "addons/terrain_3d/plugin.cfg").read_text(encoding="utf-8")
        self.assertIn('version="1.1.0"', terrain)

    def test_desktop_native_libraries(self):
        addons = ROOT / "addons"
        steam = addons / "godotsteam"
        terrain = addons / "terrain_3d/bin"
        mac = [steam / "osx/libsteam_api.dylib"]
        linux = [steam / "linux64/libsteam_api.so"]
        windows = [steam / "win64/steam_api64.dll"]
        for mode in ("debug", "release"):
            mac.extend([steam / f"osx/libgodotsteam.macos.template_{mode}.dylib",
                        terrain / f"libterrain.macos.{mode}.framework/libterrain.macos.{mode}"])
            linux.extend([steam / f"linux64/libgodotsteam.linux.template_{mode}.x86_64.so",
                          terrain / f"libterrain.linux.{mode}.x86_64.so"])
            windows.extend([steam / f"win64/libgodotsteam.windows.template_{mode}.x86_64.dll",
                            terrain / f"libterrain.windows.{mode}.x86_64.dll"])
        for path in mac:
            with self.subTest(path=path), path.open("rb") as stream:
                builder.check_mach_o(stream.read(1024))
        for path in linux:
            with self.subTest(path=path), path.open("rb") as stream:
                header = stream.read(20)
                self.assertEqual(header[:6], b"\x7fELF\x02\x01")
                self.assertEqual(struct.unpack_from("<H", header, 18)[0], 62)
        for path in windows:
            with self.subTest(path=path), path.open("rb") as stream:
                header = stream.read(64)
                self.assertEqual(header[:2], b"MZ")
                stream.seek(struct.unpack_from("<I", header, 60)[0])
                self.assertEqual(stream.read(6), b"PE\0\0\x64\x86")

    def test_gltf_external_files(self):
        for folder in ("assets", "blender", "scenes"):
            for model in (ROOT / folder).rglob("*.gltf"):
                data = json.loads(model.read_text(encoding="utf-8-sig"))
                for group in ("images", "buffers"):
                    for item in data.get(group, []):
                        uri = item.get("uri", "")
                        if not uri or uri.startswith("data:"):
                            continue
                        with self.subTest(model=model, uri=uri):
                            resource = (model.parent / unquote(uri)).resolve()
                            self.assertTrue(resource.is_relative_to(ROOT))
                            self.assertTrue(resource.is_file(), resource)
                            if group == "buffers":
                                self.assertGreaterEqual(resource.stat().st_size, item["byteLength"])

    def test_import_sidecars_and_script_ids(self):
        ids = {}
        for folder in ("scripts", "assets", "scenes"):
            for path in (ROOT / folder).rglob("*"):
                if path.suffix in (".import", ".uid"):
                    self.assertTrue(path.with_suffix("").is_file(), f"Orphan: {path}")
                if path.suffix == ".gd":
                    uid = path.with_suffix(".gd.uid").read_text(encoding="utf-8").strip()
                    self.assertRegex(uid, r"^uid://[a-z0-9]+$")
                    self.assertNotIn(uid, ids, f"Duplicate UID: {path} and {ids.get(uid)}")
                    ids[uid] = path
