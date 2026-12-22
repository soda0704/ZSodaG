"""Build a verified Windows release payload, then its installer and portable ZIP.

Run from any directory with Python 3: python tools/build_playtest.py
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
from tempfile import TemporaryDirectory
import zipfile

ROOT = Path(__file__).resolve().parent.parent
RUNTIME_FILES = (
    "NorthernLab.exe", "steam_api64.dll", "steam_appid.txt", "game_actions_480.vdf",
    "libgodotsteam.windows.template_release.x86_64.dll",
    "libterrain.windows.release.x86_64.dll",
)
AUDIT_SCHEMA = 2


def runtime_manifest(payload: Path) -> dict[str, str]:
    for name in RUNTIME_FILES:
        if not (payload / name).is_file():
            raise RuntimeError(f"Missing runtime file: {name}; rebuild the candidate")
    return {name: digest(payload / name) for name in RUNTIME_FILES}


def write_json_atomic(path: Path, data: dict) -> None:
    temporary = path.with_suffix(".tmp")
    temporary.write_text(json.dumps(data, ensure_ascii=False, indent=2), encoding="utf-8")
    temporary.replace(path)


def read_record(path: Path) -> dict:
    try:
        data = json.loads(path.read_text(encoding="utf-8"))
        if data.get("schema") == AUDIT_SCHEMA:
            return data
    except (OSError, ValueError, AttributeError):
        pass
    raise RuntimeError(f"No supported provenance in {path.name}; rebuild the candidate")


def checkout_provenance(godot: str, version: str, dirty_before: bool) -> dict:
    def output(args: list[str]) -> str:
        return subprocess.check_output(args, cwd=ROOT, text=True, timeout=30).strip()

    return {
        "version": version,
        "revision": output(["git", "rev-parse", "HEAD"]),
        "dirty_checkout": dirty_before,
        "godot_version": output([godot, "--version"]),
        "network_identity": re.search(
            r'identity="([^"]+)"', (ROOT / "network_build.cfg").read_text(encoding="utf-8")
        )[1],
    }


def run(args: list[str], name: str, timeout: int = 300) -> None:
    print(name, flush=True)
    result = subprocess.run(args, cwd=ROOT, capture_output=True, timeout=timeout)
    logs = ROOT / "tools/.local/playtest-build"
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


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--godot", type=Path, default=ROOT / "tools/.local/godotsteam-editor/godot.exe")
    parser.add_argument("--iscc", type=Path, default=ROOT / "tools/.local/inno-setup/ISCC.exe")
    parser.add_argument("--package-only", action="store_true", help="Repackage an already audited payload")
    parser.add_argument("--verify-existing", action="store_true", help="Rerun every audit on an existing candidate before packaging")
    args = parser.parse_args()
    stamp = datetime.now().strftime("%Y.%m.%d")
    payload = ROOT / "build/windows-playtest"
    output = ROOT / "build/distribution"
    payload.mkdir(parents=True, exist_ok=True)
    output.mkdir(parents=True, exist_ok=True)
    exe = payload / "NorthernLab.exe"
    godot = str(args.godot.resolve())
    candidate_path = payload / ".candidate.json"
    marker = payload / ".audited.json"
    if args.package_only and args.verify_existing:
        parser.error("--package-only and --verify-existing are mutually exclusive")
    if not args.package_only:
        if exe.exists() and not args.verify_existing:
            raise RuntimeError("Candidate folder already contains a build. Preserve or move it before rebuilding.")
        marker.unlink(missing_ok=True)
        if not args.verify_existing:
            version = re.search(r'config/version="([^"]+)"', (ROOT / "project.godot").read_text(encoding="utf-8"))[1]
            if not re.fullmatch(r"\d+(?:\.\d+){0,3}", version):
                raise ValueError("The manually configured version must be numeric")
            dirty_before = bool(subprocess.check_output(
                ["git", "--no-optional-locks", "status", "--porcelain"], cwd=ROOT, timeout=30
            ).strip())
            run([godot, "--headless", "--editor", "--path", str(ROOT), "--import"], "import")
            run([godot, "--headless", "--path", str(ROOT), "--script", "tools/prepare_level_loading.gd"], "loading-plan")
            run([godot, "--headless", "--path", str(ROOT), "--script", "tools/prepare_export_resources.gd"], "resources")
            run([godot, "--headless", "--path", str(ROOT), "--script", "tools/write_build_identity.gd"], "identity")
            provenance = checkout_provenance(godot, version, dirty_before)
            run([godot, "--headless", "--path", str(ROOT), "--export-release", "Windows Playtest", str(exe)], "export", 600)
            (payload / "steam_appid.txt").write_text("480\n", encoding="ascii")
            shutil.copy2(ROOT / "game_actions_480.vdf", payload / "game_actions_480.vdf")
            write_json_atomic(candidate_path, {"schema": AUDIT_SCHEMA, "provenance": provenance,
                                               "runtime": runtime_manifest(payload),
                                               "documents": {name: digest(path) for name, path in distribution_sources().items()}})
        candidate = read_record(candidate_path)
        if runtime_manifest(payload) != candidate["runtime"]:
            raise RuntimeError("Candidate runtime files changed after export; rebuild the candidate")
        run(["powershell", "-NoProfile", "-ExecutionPolicy", "Bypass", "-File", str(ROOT / "tools/tests/run_export_regressions.ps1"), "-Executable", str(exe)], "package-audit", 2400)
        run(["powershell", "-NoProfile", "-ExecutionPolicy", "Bypass", "-File", str(ROOT / "tools/tests/run_export_regressions.ps1"), "-Executable", str(exe), "-Graphical"], "graphical-audit", 900)
        smoke_data = ROOT / "tools/.local/playtest-build/startup-userdata"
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
        if runtime_manifest(payload) != candidate["runtime"]:
            raise RuntimeError("Candidate runtime files changed during the audit")
        write_json_atomic(marker, candidate)
    audited = read_record(marker)
    if runtime_manifest(payload) != audited["runtime"]:
        raise RuntimeError("An audited runtime file changed; rebuild the candidate")
    provenance = audited["provenance"]
    version = provenance["version"]
    if not re.fullmatch(r"\d+(?:\.\d+){0,3}", version):
        raise RuntimeError("Invalid version in the audited provenance")
    name = f"NorthernLab-Playtest-{version}-{stamp}-win64"
    # Stage only shipped files. Verify staged bytes too, not only the source paths.
    with TemporaryDirectory(prefix="playtest-package-", dir=ROOT / "tools/.local") as staging:
        clean_payload = Path(staging)
        for filename in RUNTIME_FILES:
            shutil.copy2(payload / filename, clean_payload / filename)
        if runtime_manifest(clean_payload) != audited["runtime"]:
            raise RuntimeError("Runtime files changed while staging")
        documents = distribution_sources()
        if documents.keys() != audited["documents"].keys():
            raise RuntimeError("Distribution documents changed; rebuild the candidate")
        for filename, source in documents.items():
            dest = clean_payload / filename
            dest.parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(source, dest)
            if digest(dest) != audited["documents"][filename]:
                raise RuntimeError(f"Distribution document changed: {filename}; rebuild the candidate")
        package(args, clean_payload, output, name, version, stamp, provenance)


def distribution_sources() -> dict[str, Path]:
    paths = {
        "start_here.txt": ROOT / "tools/distribution/start_here.txt",
        "Licenses/Crafting-Attribution.md": ROOT / "assets/models/crafting/readme.md",
        "Licenses/godot_license.txt": ROOT / "tools/distribution/godot_license.txt",
        "Licenses/godot_copyright.txt": ROOT / "tools/distribution/godot_copyright.txt",
    }
    for base in (ROOT / "assets", ROOT / "addons"):
        for source in base.rglob("*"):
            if source.is_file() and source.suffix.lower() in (".txt", ".md") and any(
                word in source.stem.lower() for word in ("license", "attribution", "credits", "ofl")
            ):
                paths["Licenses/" + source.relative_to(ROOT).as_posix()] = source
    return paths


def package(args: argparse.Namespace, payload: Path, output: Path, name: str, version: str,
            stamp: str, provenance: dict) -> None:
    info = {"product": "NorthernLab Playtest", "version": version, "date": stamp, "platform": "Windows 10/11 x64", "configuration": "release", "steam_app_id": 480, "network_identity": provenance["network_identity"], "provenance": provenance, "files": {p.relative_to(payload).as_posix(): digest(p) for p in distributable_files(payload) if p.name not in ("BUILD_INFO.json", ".audited.json")}}
    (payload / "BUILD_INFO.json").write_text(json.dumps(info, ensure_ascii=False, indent=2), encoding="utf-8")
    run([str(args.iscc.resolve()), f"/DGameVersion={version}", f"/DPackageName={name}", f"/DPayloadDir={payload}", f"/DOutputDir={output}", str(ROOT / "tools/distribution/playtest.iss")], "installer", 600)
    archive = output / f"{name}-Portable.zip"
    print("portable", flush=True)
    with zipfile.ZipFile(archive, "w", compression=zipfile.ZIP_DEFLATED, compresslevel=1) as target:
        for source in distributable_files(payload):
            if source.name != ".audited.json":
                target.write(source, Path("NorthernLab Playtest") / source.relative_to(payload))
    files = [output / f"{name}-Setup.exe", archive]
    (output / f"{name}-SHA256.txt").write_text("".join(f"{digest(p)}  {p.name}\n" for p in files), encoding="utf-8")
    for path in files:
        print(f"READY {path} ({path.stat().st_size:,} bytes)")


if __name__ == "__main__":
    main()
