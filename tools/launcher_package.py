"""Noninteractive cross-export backend for the NorthernLab Windows launcher."""
import argparse
import hashlib
import os
from pathlib import Path
import re
import shutil
import stat
import struct
import subprocess
import sys
import tarfile
import tempfile
import time
import zipfile

STAGES = ("prepare_level_loading", "prepare_export_resources", "write_build_identity")
TARGETS = {"windows": "Windows Playtest", "linux": "Linux Playtest", "macos": "macOS Playtest"}
LINUX_FILES = ("NorthernLab.x86_64", "NorthernLab.pck", "libsteam_api.so",
               "libgodotsteam.linux.template_release.x86_64.so", "libterrain.linux.release.x86_64.so")
LINUX_LAUNCHER = """#!/usr/bin/env sh
set -eu
base=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
cd "$base"
export LD_LIBRARY_PATH="$base${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
exec "$base/NorthernLab.x86_64" "$@" -- --offline-demo
"""


def check_cancel(flag):
    if flag.exists():
        raise RuntimeError("Build cancelled by the launcher.")


def run(argv, folder, flag, label):
    print(label, flush=True)
    check_cancel(flag)
    with subprocess.Popen([str(x) for x in argv], cwd=folder, stdin=subprocess.DEVNULL,
                          creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0)) as proc:
        while proc.poll() is None:
            if flag.exists():
                if os.name == "nt":
                    subprocess.run(["taskkill.exe", "/T", "/F", "/PID", str(proc.pid)],
                                   creationflags=subprocess.CREATE_NO_WINDOW,
                                   stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
                else:
                    proc.terminate()
                if proc.poll() is None:
                    proc.kill()
                check_cancel(flag)
            time.sleep(.15)
        if proc.returncode:
            raise RuntimeError(f"{label} failed (exit {proc.returncode}).")


def snapshot(root, destination, cancel):
    listing = subprocess.check_output(["git", "ls-files", "-z", "--cached", "--others",
                                       "--exclude-standard"], cwd=root)
    for name in set(os.fsdecode(listing).split("\0")):
        if not name or Path(name).parts[0] in {".git", ".godot", "build"}:
            continue
        if name.startswith("tools/.local/"):
            continue
        check_cancel(cancel)
        src = root / name
        if not src.is_file():
            continue
        if src.is_symlink() and not src.resolve().is_relative_to(root):
            raise RuntimeError(f"Source symlink leaves checkout: {name}")
        if src.stat().st_size < 200 and src.read_bytes().startswith(b"version https://git-lfs.github.com/spec/v1"):
            if name.startswith(("assets/", "addons/")):
                raise RuntimeError(f"Git LFS content missing: {name}. Fetch project LFS assets.")
        out = destination / name
        out.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(src, out)


def native_template(godot, target):
    value = subprocess.check_output([str(godot), "--version"], text=True,
                                    creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0)).strip()
    match = re.search(r"(?m)^(4\.7(?:\.2)?\.stable)(?:\.|$)", value)
    if not match:
        raise RuntimeError(f"Playtest packages require Godot 4.7 / 4.7.2 stable; got {value}.")
    version = match[1]
    standard = Path(os.environ["APPDATA"]) / "Godot" / "export_templates" / version
    portable = godot.parent / "editor_data" / "export_templates" / version
    names = {"windows": "windows_release_x86_64.exe",
             "linux": "linux_release.x86_64", "macos": "macos.zip"}
    if not any((path / names[target]).is_file() for path in (standard, portable)):
        raise RuntimeError(f"Install the matching Godot {version} export templates (missing {names[target]}).")
    return value


def check_mach_o(raw):
    magic, count = struct.unpack_from(">II", raw)
    if magic not in {0xCAFEBABE, 0xCAFEBABF} or not 1 <= count <= 16:
        raise ValueError("Not a universal Mach-O")
    step = 32 if magic == 0xCAFEBABF else 20
    arches = {struct.unpack_from(">I", raw, 8 + n * step)[0] for n in range(count)}
    if not {0x01000007, 0x0100000C} <= arches:
        raise ValueError("Intel or ARM64 slice missing")


def validate_mac(archive):
    import plistlib
    with zipfile.ZipFile(archive) as z:
        if z.testzip():
            raise ValueError("macOS archive CRC failed")
        names = z.namelist()
        plist, = [name for name in names if name.endswith(".app/Contents/Info.plist")]
        app = plist.removesuffix("/Info.plist")
        exe = app + "/MacOS/" + plistlib.loads(z.read(plist))["CFBundleExecutable"]
        if not ((z.getinfo(exe).external_attr >> 16) & 0o111):
            raise ValueError("App executable mode missing")
        fw = app + "/Frameworks/"
        terrain = [name for name in names if name.startswith(fw + "libterrain.macos.release.framework/")
                   and name.endswith("/libterrain.macos.release")
                   and not stat.S_ISLNK(z.getinfo(name).external_attr >> 16)]
        if not terrain or not any(name.startswith(app + "/Resources/") and name.endswith(".pck")
                                  and z.getinfo(name).file_size > 0 for name in names):
            raise ValueError("macOS resource pack or Terrain3D is missing")
        for path in [exe, fw + "libsteam_api.dylib",
                     fw + "libgodotsteam.macos.template_release.dylib", *terrain]:
            with z.open(path) as f:
                check_mach_o(f.read(520))


def checksum(package):
    digest = hashlib.sha256()
    with package.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(chunk)
    package.with_suffix(package.suffix + ".sha256").write_text(
        f"{digest.hexdigest()}  {package.name}\n", encoding="ascii")


def build(target, root, godot, session):
    if sys.version_info < (3, 11):
        raise RuntimeError("Python 3.11+ is required for playtest packaging.")
    version = native_template(godot, target)
    cancel = session / "cancel.flag"
    with tempfile.TemporaryDirectory(prefix="nl-") as staging:
        build_from_snapshot(target, root, godot, session, version, cancel, Path(staging))


def build_from_snapshot(target, root, godot, session, version, cancel, work):
    print("Preparing an isolated copy of current sources...", flush=True)
    snapshot(root, work, cancel)
    payload = work / "build" / target
    payload.mkdir(parents=True)
    notices = ("godot_license.txt", "godot_copyright.txt")
    if target == "windows":
        (work / "tools/.local").mkdir(exist_ok=True)
        local_iscc = root / "tools/.local/inno-setup/ISCC.exe"
        options = [os.environ.get("ISCC"), str(local_iscc), shutil.which("ISCC.exe")]
        for key in ("ProgramFiles(x86)", "ProgramFiles", "LOCALAPPDATA"):
            if os.environ.get(key):
                options.append(str(Path(os.environ[key]) / "Inno Setup 7" / "ISCC.exe"))
        iscc = next((Path(p) for p in options if p and Path(p).is_file()), None)
        if not iscc:
            raise RuntimeError("Install Inno Setup 7 to build the Windows installer.")
        run([sys.executable, work / "tools/build_playtest.py", "--godot", godot, "--iscc", iscc],
            work, cancel, "Building and auditing Windows installer")
        reports = list((work / "build/distribution").iterdir())
        if not any(p.name.endswith("-Setup.exe") for p in reports) or not any(p.name.endswith("-Portable.zip") for p in reports):
            raise RuntimeError("Windows installer or portable package missing")
    else:
        override = work / "override.cfg"
        original = override.read_bytes() if override.exists() else None
        try:
            override.write_bytes((original or b"") + b"\n[editor]\nimport/use_multiple_threads=false\n")
            run([godot, "--headless", "--editor", "--path", work, "--import"], work, cancel, "Importing resources")
        finally:
            if original is None:
                override.unlink(missing_ok=True)
            else:
                override.write_bytes(original)
        for stage in STAGES:
            run([godot, "--headless", "--path", work, "--script", f"res://tools/{stage}.gd"], work, cancel, stage)
        export = payload / ("NorthernLab.x86_64" if target == "linux" else "NorthernLab.zip")
        run([godot, "--headless", "--path", work, "--export-release", TARGETS[target], export],
            work, cancel, f"Exporting {TARGETS[target]}")
        for name in notices:
            shutil.copyfile(work / "tools/distribution" / name, payload / name)
        if target == "linux":
            for name in LINUX_FILES:
                if not (payload / name).is_file() or not (payload / name).stat().st_size:
                    raise RuntimeError(f"Linux runtime file missing: {name}")
            with export.open("rb") as file:
                header = file.read(20)
            if header[:5] != b"\x7fELF\x02" or header[18:20] != b"\x3e\x00":
                raise RuntimeError("Linux executable is not x86_64 ELF")
            (payload / "Play-Offline.sh").write_bytes(LINUX_LAUNCHER.encode("ascii"))
            package = payload.parent / "NorthernLab-Linux-x86_64.tar.gz"
            with tarfile.open(package, "w:gz") as tar:
                for file in sorted(payload.iterdir()):
                    check_cancel(cancel)
                    item = tar.gettarinfo(str(file), "NorthernLab/" + file.name)
                    item.mode = 0o755 if file.name in {"Play-Offline.sh", export.name} else 0o644
                    with file.open("rb") as stream:
                        tar.addfile(item, stream)
            checksum(package)
            reports = [package, package.with_suffix(package.suffix + ".sha256")]
        else:
            validate_mac(export)
            checksum(export)
            reports = [export, export.with_suffix(".zip.sha256"), *(payload / n for n in notices)]
    check_cancel(cancel)
    output = root / "build" / "playtest-packages" / target / session.name
    pending = output.with_name(output.name + ".pending")
    pending.mkdir(parents=True, exist_ok=False)
    for item in reports:
        if item.is_file():
            shutil.copy2(item, pending / item.name)
    (pending / "BUILD-INFO.txt").write_text(f"target={target}\nengine={version}\nnative_validation={'Windows helper' if target == 'windows' else 'not run on Windows host'}\n")
    check_cancel(cancel)
    pending.rename(output)
    print(f"Package files: {output}", flush=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--target", choices=TARGETS, required=True)
    for name in ("root", "godot", "session"):
        parser.add_argument("--" + name, type=Path, required=True)
    args = parser.parse_args()
    try:
        build(args.target, args.root.resolve(), args.godot.resolve(), args.session.resolve())
    except (OSError, RuntimeError, ValueError, subprocess.SubprocessError) as error:
        print(f"Package build failed: {error}", file=sys.stderr, flush=True)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
