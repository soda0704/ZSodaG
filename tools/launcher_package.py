"""Isolated release export for the launcher, CLI and native runners."""
import argparse
import hashlib
import os
import platform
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

GODOT_VERSION = "4.8.stable"
STAGES = ("prepare_level_loading", "prepare_export_resources", "write_build_identity")
TARGETS = {"windows": "Windows", "linux": "Linux", "macos": "macOS"}
PAIR = "linux-macos"
TEMPLATES = {"windows": "windows_release_x86_64.exe",
             "linux": "linux_release.x86_64", "macos": "macos.zip"}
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
    log = None
    if "--headless" in argv and "--log-file" not in argv:
        log = folder / ".export-step.log"
        log.unlink(missing_ok=True)
        argv = [argv[0], "--log-file", log, *argv[1:]]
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
    if log is not None:
        with log.open(encoding="utf-8", errors="replace") as stream:
            for line in stream:
                if line.startswith(("ERROR:", "SCRIPT ERROR:", "SHADER ERROR:", "FAIL ", "Unicode parsing error")):
                    raise RuntimeError(f"{label}: {line.strip()}")


def snapshot(root, destination, cancel):
    listing = subprocess.check_output(["git", "ls-files", "-z", "--cached", "--others",
                                       "--exclude-standard", "--", "addons", "assets", "scenes",
                                       "scripts", "tools", "project.godot", "export_presets.cfg",
                                       "default_bus_layout.tres", "game_actions_480.vdf"], cwd=root)
    directories = set()
    for name in set(os.fsdecode(listing).split("\0")):
        if not name or name.startswith(("tools/.local/", "tools/feedback_service/")):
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
        if out.parent not in directories:
            out.parent.mkdir(parents=True, exist_ok=True)
            directories.add(out.parent)
        shutil.copy2(src, out)


def template_directory(godot, version):
    if any((godot.parent / name).is_file() for name in ("_sc_", "._sc_")):
        data = godot.parent / "editor_data"
    elif sys.platform == "win32":
        data = Path(os.environ["APPDATA"]) / "Godot"
    elif sys.platform == "darwin":
        data = Path.home() / "Library/Application Support/Godot"
    else:
        data = Path(os.environ.get("XDG_DATA_HOME") or Path.home() / ".local/share") / "godot"
    return data / "export_templates" / version


def platforms(target):
    return ("linux", "macos") if target == PAIR else (target,)


def native_template(godot, target):
    value = subprocess.check_output([str(godot), "--version"], text=True,
                                    timeout=20, creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0)).strip()
    match = re.search(rf"(?m)^({re.escape(GODOT_VERSION)})(?:\.|$)", value)
    if not match:
        raise RuntimeError(f"Release packages require Godot 4.8 stable; got {value}.")
    version = match[1]
    directory = template_directory(godot, version)
    marker = directory / "version.txt"
    if marker.is_file() and marker.read_text(encoding="utf-8").strip() != version:
        raise RuntimeError(f"Template version mismatch: expected {version} in {marker}")
    missing = [TEMPLATES[t] for t in platforms(target)
               if not (directory / TEMPLATES[t]).is_file() or not (directory / TEMPLATES[t]).stat().st_size]
    if missing:
        raise RuntimeError(f"Install Godot {version} templates in {directory}. Missing: {', '.join(missing)}")
    return value


def check_mach_o(raw):
    magic, count = struct.unpack_from(">II", raw)
    if magic not in {0xCAFEBABE, 0xCAFEBABF} or not 1 <= count <= 16:
        raise ValueError("Not a universal Mach-O")
    step = 32 if magic == 0xCAFEBABF else 20
    arches = {struct.unpack_from(">I", raw, 8 + n * step)[0] for n in range(count)}
    if not {0x01000007, 0x0100000C} <= arches:
        raise ValueError("Intel or ARM64 slice missing")


def validate_mac(archive, cancel=None):
    import plistlib
    with zipfile.ZipFile(archive) as z:
        # Reading to EOF checks CRC, including the large PCK, with cancellation.
        for item in z.infolist():
            with z.open(item) as stream:
                while stream.read(4 * 1024 * 1024):
                    if cancel is not None:
                        check_cancel(cancel)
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


def include_notices(root, payload):
    """Ship the same third-party notices on all platforms."""
    for folder in ("assets", "addons"):
        for src in (root / folder).rglob("*"):
            if src.is_file() and src.suffix.lower() in {".txt", ".md"} and any(
                word in src.stem.lower() for word in ("license", "attribution", "credits", "ofl", "readme")
            ):
                dst = payload / "Licenses" / src.relative_to(root)
                dst.parent.mkdir(parents=True, exist_ok=True)
                shutil.copyfile(src, dst)
    for name in ("godot_license.txt", "godot_copyright.txt"):
        shutil.copyfile(root / "tools/distribution" / name, payload / name)


def append_mac_notices(package, payload):
    with zipfile.ZipFile(package, "a", compression=zipfile.ZIP_DEFLATED) as archive:
        for path in sorted(payload.rglob("*")):
            if path.is_file() and (path.is_relative_to(payload / "Licenses") or path.name in {"godot_license.txt", "godot_copyright.txt"}):
                archive.write(path, path.relative_to(payload).as_posix())


def checksum(package, cancel):
    digest = hashlib.sha256()
    with package.open("rb") as stream:
        for chunk in iter(lambda: stream.read(4 * 1024 * 1024), b""):
            check_cancel(cancel)
            digest.update(chunk)
    path = package.with_suffix(package.suffix + ".sha256")
    path.write_text(f"{digest.hexdigest()}  {package.name}\n", encoding="ascii")
    return path


def build(target, root, godot, session, native_checks=False):
    if sys.version_info < (3, 11):
        raise RuntimeError("Python 3.11+ is required for release packaging.")
    cancel = session / "cancel.flag"
    check_cancel(cancel)
    version = native_template(godot, target)
    # Stage on the destination volume so publication never copies large archives.
    (root / "build").mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory(prefix=".nl-", dir=root / "build") as staging:
        build_from_snapshot(target, root, godot, session, version, cancel, Path(staging), native_checks)


def prepare(work, godot, cancel):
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


def check_native_start(target, export, cancel):
    """Smoke-test a matching native build in a temporary user profile."""
    import plistlib
    host = platform.system()
    if not ((target == "linux" and host == "Linux" and platform.machine() == "x86_64")
            or (target == "macos" and host == "Darwin")):
        return "not run (cross-export)"
    check_cancel(cancel)
    with tempfile.TemporaryDirectory(prefix="nl-smoke-") as directory:
        profile = Path(directory)
        env = dict(os.environ, HOME=directory, XDG_CONFIG_HOME=str(profile / "config"),
                   XDG_DATA_HOME=str(profile / "data"), XDG_CACHE_HOME=str(profile / "cache"))
        if target == "linux":
            exe = export
            exe.chmod(0o755)
            env["LD_LIBRARY_PATH"] = os.pathsep.join(filter(None, (str(exe.parent), env.get("LD_LIBRARY_PATH"))))
        else:
            subprocess.run(["ditto", "-x", "-k", export, profile], check=True, timeout=180)
            app, = profile.glob("*.app")
            plist = plistlib.loads((app / "Contents/Info.plist").read_bytes())
            exe = app / "Contents/MacOS" / plist["CFBundleExecutable"]
        log = profile / "startup.log"
        subprocess.run([exe, "--headless", "--log-file", log, "--", "--offline-demo", "--startup-check"],
                       cwd=exe.parent, env=env, timeout=90, check=True)
        output = log.read_text(encoding="utf-8")
        if not re.search(r"^PASS packaged executable", output, re.M) or re.search(r"^(SCRIPT ERROR|SHADER ERROR|ERROR):", output, re.M):
            raise RuntimeError(f"Native startup failed:\n{output[-2000:]}")
    return "startup passed"


class ArchiveReader:
    def __init__(self, stream, cancel):
        self.stream, self.cancel = stream, cancel
        self.digest = hashlib.sha256()

    def read(self, size):
        check_cancel(self.cancel)
        data = self.stream.read(size)
        self.digest.update(data)
        return data


def linux_archive(payload, export, cancel):
    for name in LINUX_FILES:
        path = payload / name
        if not path.is_file() or not path.stat().st_size:
            raise RuntimeError(f"Linux runtime file missing: {name}")
        if name.endswith(".pck"):
            continue
        with path.open("rb") as file:
            header = file.read(20)
        if header[:6] != b"\x7fELF\x02\x01" or header[18:20] != b"\x3e\x00":
            raise RuntimeError(f"Not an x86_64 ELF file: {name}")
    (payload / "Play-Offline.sh").write_bytes(LINUX_LAUNCHER.encode("ascii"))
    package = payload.parent / "NorthernLab-Linux-x86_64.tar.gz"
    sums = []
    # Most payload bytes are already compressed textures/audio.
    with tarfile.open(package, "w:gz", compresslevel=1, copybufsize=1024 * 1024) as tar:
        for file in sorted(payload.rglob("*")):
            if not file.is_file():
                continue
            check_cancel(cancel)
            item = tar.gettarinfo(str(file), "NorthernLab/" + file.relative_to(payload).as_posix())
            item.mode = 0o755 if file.name in {"Play-Offline.sh", export.name} else 0o644
            with file.open("rb") as stream:
                reader = ArchiveReader(stream, cancel)
                tar.addfile(item, reader)
                sums.append(f"{reader.digest.hexdigest()}  ./{file.relative_to(payload).as_posix()}\n")
        manifest = payload / "SHA256SUMS"
        manifest.write_text("".join(sums), encoding="utf-8", newline="\n")
        tar.add(manifest, "NorthernLab/SHA256SUMS")
    return package


def export_desktop(target, godot, work, cancel):
    payload = work / "build" / target
    payload.mkdir(parents=True)
    export = payload / ("NorthernLab.x86_64" if target == "linux" else "NorthernLab-macOS-Universal.zip")
    run([godot, "--headless", "--path", work, "--export-release", TARGETS[target], export],
        work, cancel, f"Exporting {TARGETS[target]}")
    check_cancel(cancel)
    print(f"Checking {target} package", flush=True)
    include_notices(work, payload)
    if target == "linux":
        package = linux_archive(payload, export, cancel)
    else:
        append_mac_notices(export, payload)
        validate_mac(export, cancel)
        package = export
    result = check_native_start(target, export, cancel)
    print(f"{target}: {result}", flush=True)
    return [package, checksum(package, cancel)], result


def windows_compiler(root):
    options = [os.environ.get("ISCC"), root / "tools/.local/inno-setup/ISCC.exe", shutil.which("ISCC.exe")]
    for key in ("ProgramFiles(x86)", "ProgramFiles", "LOCALAPPDATA"):
        if os.environ.get(key):
            options.append(Path(os.environ[key]) / "Inno Setup 7" / "ISCC.exe")
    iscc = next((Path(p) for p in options if p and Path(p).is_file()), None)
    if not iscc:
        raise RuntimeError("Install Inno Setup 7 to build the Windows installer.")
    return iscc.resolve()


def build_from_snapshot(target, root, godot, session, version, cancel, work, native_checks=False):
    iscc = windows_compiler(root) if target == "windows" else None
    print("Preparing an isolated copy of current sources...", flush=True)
    snapshot(root, work, cancel)
    details = [f"target={target}", f"engine={version}"]
    if target == "windows":
        (work / "tools/.local").mkdir(exist_ok=True)
        run([sys.executable, work / "tools/package_windows.py", "--godot", godot, "--iscc", iscc],
            work, cancel, "Building and auditing Windows installer")
        reports = list((work / "build/distribution").iterdir())
        if not any(p.name.endswith("-Setup.exe") for p in reports) or not any(p.name.endswith("-Portable.zip") for p in reports):
            raise RuntimeError("Windows installer or portable package missing")
        details.append("native_validation=Windows helper")
    else:
        prepare(work, godot, cancel)
        reports = []
        for system in platforms(target):
            files, result = export_desktop(system, godot, work, cancel)
            reports.extend(files)
            details.append(f"{system}_validation={result}")
        if native_checks:
            run([sys.executable, work / "tools/tests/native_export.py", reports[0], godot, work],
                work, cancel, "Auditing unpacked release and rendered menu")
            for test in ("project_resource_audit", "script_integrity_regression", "expedition_save_slots_regression"):
                log = work / "build" / (test + ".log")
                run([godot, "--headless", "--path", work, "--log-file", log, "--script", f"res://tools/tests/{test}.gd"],
                    work, cancel, test)
                text = log.read_text(encoding="utf-8")
                if re.search(r"^(ERROR:|SCRIPT ERROR:|SHADER ERROR:|FAIL )", text, re.M) or not re.search(r"FAILURES 0\b|failures=0\b", text):
                    raise RuntimeError(f"{test} failed:\n{text[-2000:]}")
    check_cancel(cancel)
    output = root / "build/packages" / target / session.name
    output.parent.mkdir(parents=True, exist_ok=True)
    pending = work / ".result"
    pending.mkdir()
    for item in reports:
        if item.is_file():
            shutil.move(item, pending / item.name)
    (pending / "BUILD-INFO.txt").write_text("\n".join(details) + "\n", encoding="utf-8")
    check_cancel(cancel)
    if output.exists():
        raise RuntimeError(f"Output already exists: {output}")
    pending.rename(output)
    print(f"Package files: {output}", flush=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--target", choices=[*TARGETS, PAIR], required=True)
    for name in ("root", "godot", "session"):
        parser.add_argument("--" + name, type=Path, required=True)
    args = parser.parse_args()
    try:
        build(args.target, args.root.resolve(), args.godot.resolve(), args.session.resolve())
    except (OSError, RuntimeError, ValueError, subprocess.SubprocessError, zipfile.BadZipFile, struct.error) as error:
        print(f"Package build failed: {error}", file=sys.stderr, flush=True)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
