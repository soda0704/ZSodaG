#!/usr/bin/env python3
"""Build a native release or export Linux and macOS from one project import."""
import argparse
import os
from pathlib import Path
import platform
import shutil
import subprocess
import sys
import uuid
import zipfile

ROOT = Path(__file__).resolve().parents[1]
if __package__:
    from . import launcher_package as package
else:
    sys.path.insert(0, str(ROOT / "tools"))
    import launcher_package as package


def select_target(system, target, iscc):
    native = {"Windows": "windows", "Linux": "linux", "Darwin": "macos"}.get(system)
    if not native:
        raise ValueError(f"Unsupported build host: {system}")
    target = target or native
    if target == "windows" and system != "Windows":
        raise ValueError("The installer requires Windows and Inno Setup 7.")
    if iscc and target != "windows":
        raise ValueError("--iscc is only used for the Windows installer")
    return target


def resolve_executable(value):
    executable = os.path.expanduser(value)
    if executable.lower().endswith(".app"):
        executable = os.path.join(executable, "Contents/MacOS/Godot")
    resolved = shutil.which(executable)
    if not resolved:
        raise ValueError(f"Executable not found: {value}")
    return Path(resolved).resolve()


def default_editor():
    explicit = os.environ.get("GODOT_RELEASE") or os.environ.get("GODOT_PLAYTEST") or os.environ.get("GODOT")
    if explicit:
        return explicit
    for command in ("godot", "godot4"):
        if found := shutil.which(command):
            return found
    if sys.platform == "darwin":
        for folder in (Path("/Applications"), Path.home() / "Applications"):
            app = folder / "Godot.app"
            if app.is_dir():
                return str(app)
    return "godot"


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--target", choices=[*package.TARGETS, package.PAIR],
                        help="Default: host OS. linux-macos exports both archives together.")
    parser.add_argument("--godot", default=default_editor(),
                        help="Release editor (GODOT_RELEASE, then GODOT)")
    parser.add_argument("--iscc", help="Inno Setup 7 compiler path; Windows only")
    parser.add_argument("--native-checks", action="store_true", help="Test the archive, rendered menu and project on this host (requires a display)")
    args = parser.parse_args()
    try:
        system = platform.system()
        target = select_target(system, args.target, args.iscc)
        if args.native_checks and (system, target) not in {("Linux", "linux"), ("Darwin", "macos")}:
            raise ValueError("--native-checks requires the matching Linux or macOS target.")
        godot = resolve_executable(args.godot)
        if args.iscc:
            os.environ["ISCC"] = str(resolve_executable(args.iscc))
        session = ROOT / "tools/.local/launcher-logs/sessions" / uuid.uuid4().hex
        package.build(target, ROOT, godot, session, args.native_checks)
    except (ValueError, RuntimeError, OSError, subprocess.SubprocessError, zipfile.BadZipFile) as error:
        print(f"Build failed: {error}", file=sys.stderr)
        return 2
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
