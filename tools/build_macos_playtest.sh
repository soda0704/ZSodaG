#!/usr/bin/env bash
# Run in a disposable checkout; resource prep updates generated files.
set -euo pipefail
root="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$root"
godot="${GODOT:-godot}"
version="$("$godot" --version)"
case "$version" in
  4.7.stable.*|4.7.2.stable.*) ;;
  *) printf 'Expected matching Godot 4.7 editor and templates; found %s\n' "$version" >&2; exit 1 ;;
esac
out="$root/build/macos-playtest"
test ! -e "$out" || { printf 'Move the older output first: %s\n' "$out" >&2; exit 1; }
"$godot" --headless --editor --path "$root" --import
for script in prepare_level_loading prepare_export_resources write_build_identity; do
  "$godot" --headless --path "$root" --script "res://tools/$script.gd"
done
mkdir -p "$out"
"$godot" --headless --path "$root" --export-release "macOS Playtest" "$out/NorthernLab.zip"
python3 - "$out/NorthernLab.zip" <<'PY'
import hashlib, plistlib, stat, struct, sys, zipfile
from pathlib import Path
archive = Path(sys.argv[1])
with zipfile.ZipFile(archive) as z:
    bad = z.testzip()
    if bad:
        raise SystemExit(f"Corrupt ZIP member: {bad}")
    names = set(z.namelist())
    plists = [n for n in names if n.endswith(".app/Contents/Info.plist")]
    if len(plists) != 1:
        raise SystemExit("Expected one .app bundle")
    app = plists[0].removesuffix("/Contents/Info.plist")
    plist = plistlib.loads(z.read(plists[0]))
    executable = app + "/Contents/MacOS/" + plist["CFBundleExecutable"]
    fw = app + "/Contents/Frameworks/"
    terrain = [n for n in names if n.startswith(fw + "libterrain.macos.release.framework/")
               and n.endswith("/libterrain.macos.release")
               and not stat.S_ISLNK(z.getinfo(n).external_attr >> 16)]
    if not terrain or not any(n.startswith(app + "/Contents/Resources/") and n.endswith(".pck")
                              and z.getinfo(n).file_size > 0 for n in names):
        raise SystemExit("Missing Terrain3D binary or resource pack")
    for n in [executable, fw + "libsteam_api.dylib",
              fw + "libgodotsteam.macos.template_release.dylib", *terrain]:
        info = z.getinfo(n)
        if n == executable and not ((info.external_attr >> 16) & 0o111):
            raise SystemExit(f"Game executable has no execute bit: {n}")
        with z.open(info) as f:
            magic, count = struct.unpack(">II", f.read(8))
            if magic not in {0xCAFEBABE, 0xCAFEBABF} or not 1 <= count <= 16:
                raise SystemExit(f"Expected a universal Mach-O: {n}")
            width = 32 if magic == 0xCAFEBABF else 20
            found = {struct.unpack_from(">I", f.read(width))[0] for _ in range(count)}
            if not {0x01000007, 0x0100000C} <= found:
                raise SystemExit(f"Missing Intel or Apple Silicon slice: {n}")
        print(f"Verified both Mach-O architectures: {n}")
digest = hashlib.sha256()
with archive.open("rb") as f:
    for block in iter(lambda: f.read(1024 * 1024), b""):
        digest.update(block)
archive.with_suffix(".zip.sha256").write_text(f"{digest.hexdigest()}  {archive.name}\n", encoding="ascii")
PY
install -m 644 tools/distribution/godot_license.txt tools/distribution/godot_copyright.txt "$out/"
printf 'Built and inspected %s; launch on a macOS 15+ test machine before distribution.\n' "$out/NorthernLab.zip"
