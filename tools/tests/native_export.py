"""Verify the shipped archive in isolation on the matching desktop OS."""
import hashlib
import os
from pathlib import Path
import platform
import plistlib
import re
import shutil
import subprocess
import sys
import tarfile
import tempfile


def verify_log(text, markers):
    problems = re.findall(r"^(?:SCRIPT ERROR:|SHADER ERROR:|ERROR:|FAIL |Unicode parsing error).*", text, re.M)
    if problems:
        raise RuntimeError("\n".join(problems[:8]))
    for marker in markers:
        if not any(line.startswith(marker) for line in text.splitlines()):
            raise RuntimeError(f"Missing test result: {marker}")


def setting(path, key):
    match = re.search(r'^' + re.escape(key) + r'="([^"]+)"$', path.read_text(encoding="utf-8"), re.M)
    if not match:
        raise RuntimeError(f"Missing {key} in {path.name}")
    return match[1]


def unpack(package, root, env):
    if platform.system() == "Linux":
        if not hasattr(tarfile, "data_filter"):
            raise RuntimeError("Archive checks need Python 3.11.4+ with tarfile.data_filter")
        with tarfile.open(package) as archive:
            archive.extractall(root, filter="data")
        game = root / "NorthernLab"
        subprocess.run(["sha256sum", "--check", "--quiet", "SHA256SUMS"], cwd=game, check=True)
        env["LD_LIBRARY_PATH"] = str(game)
        return game / "Play-Offline.sh", game / "NorthernLab.pck"
    subprocess.run(["ditto", "-x", "-k", package, root], check=True, timeout=300)
    app, = root.glob("*.app")
    contents = app / "Contents"
    info = plistlib.loads((contents / "Info.plist").read_bytes())
    pack, = (contents / "Resources").glob("*.pck")
    return contents / "MacOS" / info["CFBundleExecutable"], pack


def setup_audit_editor(editor, root, work):
    # Keep both app bundles intact. The editor loads debug extensions even
    # with a release PCK, so only expose those libraries beside the audit.
    directory = root / "audit"
    directory.mkdir()
    if platform.system() == "Linux":
        runner = directory / "AuditGodot"
        shutil.copy2(editor, runner)
        paths = ("godotsteam/linux64/libgodotsteam.linux.template_debug.x86_64.so",
                 "godotsteam/linux64/libsteam_api.so",
                 "terrain_3d/bin/libterrain.linux.debug.x86_64.so")
    else:
        runner = editor
        paths = ("godotsteam/osx/libgodotsteam.macos.template_debug.dylib",
                 "godotsteam/osx/libsteam_api.dylib",
                 "terrain_3d/bin/libterrain.macos.debug.framework")
    for path in paths:
        src = work / "addons" / path
        alias = directory / "addons" / path
        alias.parent.mkdir(parents=True, exist_ok=True)
        alias.symlink_to(src, target_is_directory=src.is_dir())
        (directory / src.name).symlink_to(src, target_is_directory=src.is_dir())
    return runner, directory


def audit(package, editor, work):
    with package.open("rb") as stream:
        digest = hashlib.file_digest(stream, "sha256").hexdigest()
    if package.with_name(package.name + ".sha256").read_text().split()[0] != digest:
        raise RuntimeError("Archive checksum mismatch")
    print("Archive", package.name, digest, platform.system(), platform.machine(), flush=True)
    with tempfile.TemporaryDirectory(prefix="NorthernLab QA ") as name:
        root = Path(name)
        env = dict(os.environ, HOME=name, XDG_CONFIG_HOME=str(root / "config"),
                   XDG_DATA_HOME=str(root / "data"), XDG_CACHE_HOME=str(root / "cache"),
                   NORTHERNLAB_EXPORT_MANIFEST=str(work / "tools/.local/export_resources.json"),
                   NORTHERNLAB_EXPECTED_IDENTITY=setting(work / "network_build.cfg", "identity"),
                   NORTHERNLAB_EXPECTED_VERSION=setting(work / "project.godot", "config/version"))
        exe, pack = unpack(package, root, env)
        graphics = ["--windowed", "--resolution", "1280x720", "--audio-driver", "Dummy"]
        # Xvfb uses software GL. Leave macOS on the project's normal renderer:
        # the VM's ANGLE fallback cannot link the full Terrain3D material.
        if platform.system() == "Linux":
            graphics.extend(["--rendering-method", "gl_compatibility", "--rendering-driver", "opengl3"])

        def launch(label, args, markers, cwd=pack.parent):
            log = root / (label + ".log")
            print("Run", label, Path(args[0]).name, flush=True)
            # Godot closes its log before final resource cleanup. Keep the
            # process output too, so shutdown errors cannot escape the audit.
            output = root / (label + ".console")
            with output.open("wb") as stream:
                try:
                    subprocess.run([args[0], "--log-file", log, *args[1:]], cwd=cwd,
                                   env=env, timeout=1200 if label == "menu_export_render_regression" else 600,
                                   stdout=stream, stderr=subprocess.STDOUT, check=True)
                finally:
                    stream.flush()
                    console = output.read_text(encoding="utf-8", errors="replace")
                    print(console, flush=True)
            verify_log(log.read_text(encoding="utf-8") + "\n" + console, markers)
            print("Verified", label, flush=True)

        launch("release", [exe, *graphics, "--", "--offline-demo", "--startup-check", "--check-menu"],
               ["PASS packaged executable starts display calibration",
                "PASS packaged executable starts the main menu and music", "PASS rendered menu on "])
        runner, directory = setup_audit_editor(editor, root, work)
        if platform.system() == "Linux":
            env["LD_LIBRARY_PATH"] = str(directory)
        failures = []
        for test, marker in (("export_resources_regression", "EXPORT RESOURCES RESULT []"),
                             ("export_new_game_regression", "EXPORT NEW GAME RESULT []"),
                             ("menu_export_render_regression", "EXPORTED MENU RESULT []")):
            visual = test == "menu_export_render_regression"
            args = [runner, "--path", directory, "--main-pack", pack, "--script", work / f"tools/tests/{test}.gd"]
            args.extend(graphics if visual else ["--headless"])
            # Apple virtual GPUs can lose the MoltenVK device when the full
            # terrain is attached. Keep the release launch on its default driver.
            if visual and platform.system() == "Darwin" and os.getenv("GITHUB_ACTIONS") == "true":
                args.extend(["--rendering-driver", "metal"])
            try:
                launch(test, [*args, "--", "--offline-demo"], [marker], directory)
            except (RuntimeError, subprocess.SubprocessError) as error:
                failures.append(f"{test}: {error}")
                if test == "export_resources_regression":
                    break  # Other tests require the same extensions and resources.
        if failures:
            raise RuntimeError("\n".join(failures))


if __name__ == "__main__":
    audit(*map(Path, sys.argv[1:]))
