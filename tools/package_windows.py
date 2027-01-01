"""Build a verified Windows release payload, then its installer and portable ZIP.

Run from any directory with Python 3: python tools/package_windows.py
Requires the matching Godot release template and Inno Setup 7 compiler.
Existing developer builds are never replaced. Failed audits stop packaging.
"""
from __future__ import annotations

import argparse
from datetime import datetime
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
from tempfile import TemporaryDirectory
import zipfile

# Embeddable Python may omit the script directory from sys.path.
if __package__:
    from .launcher_package import include_notices, native_template
else:
    if __name__ == "__main__":
        sys.path.insert(0, str(Path(__file__).resolve().parent))
    from launcher_package import include_notices, native_template

ROOT = Path(__file__).resolve().parent.parent


def run(args: list[str], name: str, timeout: int = 300) -> None:
    print(name, flush=True)
    result = subprocess.run(args, cwd=ROOT, capture_output=True, timeout=timeout)
    logs = ROOT / "tools/.local/release-build"
    logs.mkdir(parents=True, exist_ok=True)
    (logs / f"{name}.stdout.log").write_bytes(result.stdout)
    (logs / f"{name}.stderr.log").write_bytes(result.stderr)
    output = (result.stdout + result.stderr).decode("utf-8", "replace")
    if result.returncode or re.search(r"(?m)^(?:SCRIPT ERROR:|ERROR:|FAIL |Unicode parsing error)", output):
        raise RuntimeError(f"{name} failed ({result.returncode}); see {logs}")


def digest(path: Path) -> str:
    with path.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def distributable_files(payload: Path) -> list[Path]:
    return [p for p in sorted(payload.rglob("*"))
            if p.is_file() and p.relative_to(payload).parts[0].lower() != "saves"]


RUNTIME_FILES = (
    "NorthernLab.exe", "steam_api64.dll", "steam_appid.txt", "game_actions_480.vdf",
    "libgodotsteam.windows.template_release.x86_64.dll", "libterrain.windows.release.x86_64.dll",
)


def payload_identity(payload: Path, version: str) -> dict:
    identity = (ROOT / "network_build.cfg").read_text(encoding="utf-8")
    network = re.search(r'identity="([0-9a-f]{64})"', identity)
    if not network:
        raise RuntimeError("Missing or invalid network identity")
    return {"version": version, "network_identity": network[1],
            "files": {name: digest(payload / name) for name in RUNTIME_FILES}}


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--godot", type=Path, default=os.environ.get("GODOT_RELEASE") or os.environ.get("GODOT_PLAYTEST") or ROOT / "tools/.local/godotsteam-editor/godot.exe")
    parser.add_argument("--iscc", type=Path, default=ROOT / "tools/.local/inno-setup/ISCC.exe")
    parser.add_argument("--package-only", action="store_true", help="Repackage an already audited payload")
    parser.add_argument("--verify-existing", action="store_true", help="Rerun every audit on an existing candidate before packaging")
    args = parser.parse_args()
    version = re.search(r'config/version="([^"]+)"', (ROOT / "project.godot").read_text(encoding="utf-8"))[1]
    if not re.fullmatch(r"\d+(?:\.\d+){0,3}", version):
        raise ValueError("The manually configured version must be numeric")
    stamp = datetime.now().strftime("%Y.%m.%d")
    name = f"NorthernLab-{version}-{stamp}-win64"
    payload = ROOT / "build/windows-release"
    output = ROOT / "build/distribution"
    payload.mkdir(parents=True, exist_ok=True)
    output.mkdir(parents=True, exist_ok=True)
    exe = payload / "NorthernLab.exe"
    godot = str(args.godot.resolve())
    marker = payload / ".audited.json"
    if not args.package_only:
        native_template(Path(godot), "windows")
        if exe.exists() and not args.verify_existing:
            raise RuntimeError("Candidate folder already contains a build. Preserve or move it before rebuilding.")
        marker.unlink(missing_ok=True)
        if not args.verify_existing:
            run([godot, "--headless", "--editor", "--path", str(ROOT), "--import"], "import", 1200)
            run([godot, "--headless", "--path", str(ROOT), "--script", "tools/prepare_level_loading.gd"], "loading-plan")
            run([godot, "--headless", "--path", str(ROOT), "--script", "tools/prepare_export_resources.gd"], "resources")
            run([godot, "--headless", "--path", str(ROOT), "--script", "tools/write_build_identity.gd"], "identity")
            run([godot, "--headless", "--path", str(ROOT), "--export-release", "Windows", str(exe)], "export", 600)
            (payload / "steam_appid.txt").write_text("480\n", encoding="ascii")
            shutil.copy2(ROOT / "game_actions_480.vdf", payload / "game_actions_480.vdf")
        before = payload_identity(payload, version)
        run(["powershell", "-NoProfile", "-ExecutionPolicy", "Bypass", "-File", str(ROOT / "tools/tests/run_export_regressions.ps1"), "-Executable", str(exe), "-Editor", godot, "-ExpectedIdentity", before["network_identity"], "-ExpectedVersion", version], "package-audit", 2400)
        run(["powershell", "-NoProfile", "-ExecutionPolicy", "Bypass", "-File", str(ROOT / "tools/tests/run_export_regressions.ps1"), "-Executable", str(exe), "-Editor", godot, "-ExpectedIdentity", before["network_identity"], "-ExpectedVersion", version, "-Graphical"], "graphical-audit", 900)
        smoke_data = ROOT / "tools/.local/release-build/startup-userdata"
        smoke_data.mkdir(parents=True, exist_ok=True)
        previous = {key: os.environ.get(key) for key in ("APPDATA", "LOCALAPPDATA")}
        try:
            os.environ.update(APPDATA=str(smoke_data), LOCALAPPDATA=str(smoke_data))
            run([str(exe), "--headless", "--", "--startup-check"], "release-startup", 60)
        finally:
            for key, value in previous.items():
                if value is None:
                    os.environ.pop(key, None)
                else:
                    os.environ[key] = value
        if before != payload_identity(payload, version):
            raise RuntimeError("Candidate changed during audit")
        marker.write_text(json.dumps(before, indent=2), encoding="utf-8")
    if not marker.is_file():
        raise RuntimeError("No complete audit found. Run --verify-existing first.")
    audited = json.loads(marker.read_text(encoding="utf-8"))
    # The candidate may contain logs, saves or files left by a previous export.
    # Only runtime files enter the clean packaging directory.
    with TemporaryDirectory(prefix="release-package-", dir=ROOT / "tools/.local") as staging:
        clean_payload = Path(staging)
        for filename in RUNTIME_FILES:
            shutil.copy2(payload / filename, clean_payload / filename)
        if audited != payload_identity(clean_payload, version):
            raise RuntimeError("Candidate or metadata changed. Run --verify-existing first.")
        package(args, clean_payload, output, name, version, stamp, audited["network_identity"])


def package(args: argparse.Namespace, payload: Path, output: Path, name: str, version: str, stamp: str, network: str) -> None:
    shutil.copy2(ROOT / "tools/distribution/start_here.txt", payload / "start_here.txt")
    include_notices(ROOT, payload)
    info = {"product": "NorthernLab", "version": version, "date": stamp, "platform": "Windows 10/11 x64", "configuration": "release", "steam_app_id": 480, "network_identity": network, "files": {p.relative_to(payload).as_posix(): digest(p) for p in distributable_files(payload) if p.name not in ("BUILD_INFO.json", ".audited.json")}}
    (payload / "BUILD_INFO.json").write_text(json.dumps(info, ensure_ascii=False, indent=2), encoding="utf-8")
    run([str(args.iscc.resolve()), f"/DGameVersion={version}", f"/DPackageName={name}", f"/DPayloadDir={payload}", f"/DOutputDir={output}", str(ROOT / "tools/distribution/northernlab.iss")], "installer", 600)
    archive = output / f"{name}-Portable.zip"
    print("portable", flush=True)
    with zipfile.ZipFile(archive, "w", compression=zipfile.ZIP_DEFLATED, compresslevel=1) as target:
        for source in distributable_files(payload):
            if source.name != ".audited.json":
                target.write(source, Path("NorthernLab") / source.relative_to(payload))
    files = [output / f"{name}-Setup.exe", archive]
    (output / f"{name}-SHA256.txt").write_text("".join(f"{digest(p)}  {p.name}\n" for p in files), encoding="utf-8")
    for path in files:
        print(f"READY {path} ({path.stat().st_size:,} bytes)")


if __name__ == "__main__":
    main()
