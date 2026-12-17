#!/usr/bin/env python3
"""Build a NorthernLab playtest for the current host."""
import argparse
import os
from pathlib import Path
import platform
import re
import shutil
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]
SUPPORTED = re.compile(r"^4\.7(?:\.2)?\.stable(?:\.|$)")


def build_command(system, godot, iscc=None):
    if system == "Windows":
        args = [sys.executable, "tools/build_playtest.py", "--godot", godot]
        return args + (["--iscc", iscc] if iscc else [])
    scripts = {"Linux": "tools/build_linux_playtest.sh",
               "Darwin": "tools/build_macos_playtest.sh"}
    if system not in scripts:
        raise ValueError(f"Unsupported build host: {system}")
    if iscc:
        raise ValueError("--iscc is only used on Windows")
    return ["bash", scripts[system]]


def resolve_executable(value):
    resolved = shutil.which(os.path.expanduser(value))
    if not resolved:
        raise ValueError(f"Executable not found: {value}")
    return str(Path(resolved).resolve())


def capture(args):
    return subprocess.check_output(args, cwd=ROOT, stdin=subprocess.DEVNULL,
                                   stderr=subprocess.STDOUT, text=True)


def template_file(system, godot, version):
    match = SUPPORTED.match(version)
    if not match:
        raise ValueError(f"Expected Godot 4.7 / 4.7.2 stable; found {version!r}")
    key = match.group().rstrip(".")
    editor_dir = Path(godot).parent
    if any((editor_dir / marker).is_file() for marker in ("_sc_", "._sc_")):
        data = editor_dir / "editor_data"
    elif system == "Windows":
        data = Path(os.environ.get("APPDATA") or Path.home() / "AppData" / "Roaming") / "Godot"
    elif system == "Darwin":
        data = Path.home() / "Library" / "Application Support" / "Godot"
    else:
        data = Path(os.environ.get("XDG_DATA_HOME") or Path.home() / ".local" / "share") / "godot"
    names = {"Windows": "windows_release_x86_64.exe",
             "Linux": "linux_release.x86_64", "Darwin": "macos.zip"}
    return data / "export_templates" / key / names[system]


def check_templates(system, godot, version):
    path = template_file(system, godot, version)
    if not path.is_file() or path.stat().st_size == 0:
        raise ValueError(f"Matching release template not found: {path}. Install the official templates for the editor version.")


def check_lfs():
    capture(["git", "lfs", "version"])
    listing = capture(["git", "lfs", "ls-files"])
    missing = []
    for line in listing.splitlines():
        fields = line.split(maxsplit=2)
        if len(fields) == 3 and fields[1] == "-" and fields[2].startswith(("assets/", "addons/")):
            missing.append(fields[2])
    if missing:
        raise ValueError("Git LFS content missing; run git lfs pull. Examples: " +
                         ", ".join(missing[:4]))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--godot", default=os.environ.get("GODOT") or "godot",
                        help="Godot executable (also GODOT environment variable)")
    parser.add_argument("--iscc", help="Inno Setup 7 compiler path; Windows only")
    args = parser.parse_args()
    try:
        system = platform.system()
        build_command(system, args.godot, args.iscc)
        godot = resolve_executable(args.godot)
        version = capture([godot, "--version"]).strip()
        if not SUPPORTED.match(version.splitlines()[-1] if version else ""):
            raise ValueError(f"Expected Godot 4.7 / 4.7.2 stable with matching templates; found {version}")
        check_lfs()
        check_templates(system, godot, version.splitlines()[-1])
        command = build_command(system, godot, resolve_executable(args.iscc) if args.iscc else None)
        if not shutil.which(command[0]):
            raise ValueError(f"Build dependency not found: {command[0]}")
        return subprocess.call(command, cwd=ROOT, env={**os.environ, "GODOT": godot})
    except (ValueError, OSError, subprocess.CalledProcessError) as error:
        print(f"Build preflight: {error}", file=sys.stderr)
        return 2


if __name__ == "__main__":
    raise SystemExit(main())
