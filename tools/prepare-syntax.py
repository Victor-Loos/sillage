#!/usr/bin/env python3
"""Prepare the pinned French parser, with no system pip installation.

All downloads are explicit build-time actions; --verify/--offline never fetch.
Mac wheels can be installed from Linux, but cannot be executed or certified here.
"""
from __future__ import annotations

import argparse
import hashlib
import json
import os
from pathlib import Path, PurePosixPath
import platform
import shutil
import stat
import subprocess
import sys
import tempfile
import urllib.request
import venv
import zipfile

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "engine"))
from sillage.paths import RESOURCE_DIR, CACHE_DIR, RUNTIME_DIR
CACHE = CACHE_DIR / "syntax"
MANIFEST = RESOURCE_DIR / "syntax-manifest.json"


def digest(path: Path) -> str:
    result = hashlib.sha256()
    with path.open("rb") as source:
        while chunk := source.read(1024 * 1024):
            result.update(chunk)
    return result.hexdigest()


def fetch(artifact: dict, offline: bool) -> Path:
    destination = CACHE / "downloads" / artifact["filename"]
    if destination.is_file() and digest(destination) == artifact["sha256"]:
        return destination
    if offline:
        raise ValueError(f"Archive absente ou altérée dans le cache : {destination.name}")
    destination.parent.mkdir(parents=True, exist_ok=True)
    temporary = destination.with_suffix(".part")
    request = urllib.request.Request(artifact["url"], headers={"User-Agent": "Sillage-syntax-preparation/1"})
    try:
        with urllib.request.urlopen(request, timeout=90) as response, temporary.open("wb") as output:
            size = 0
            while chunk := response.read(1024 * 1024):
                size += len(chunk)
                if size > artifact["sizeBytes"]:
                    raise ValueError("Archive plus volumineuse que le manifeste.")
                output.write(chunk)
        if size != artifact["sizeBytes"] or digest(temporary) != artifact["sha256"]:
            raise ValueError(f"Échec de vérification SHA-256 : {destination.name}")
        temporary.replace(destination)
    finally:
        temporary.unlink(missing_ok=True)
    return destination


def checked_extract(archive: Path, destination: Path, prefix: str = "") -> None:
    with zipfile.ZipFile(archive) as source:
        if sum(item.file_size for item in source.infolist()) > 800_000_000:
            raise ValueError("Archive décompressée trop volumineuse.")
        for item in source.infolist():
            path = PurePosixPath(item.filename)
            if path.is_absolute() or ".." in path.parts or "\\" in item.filename or stat.S_ISLNK(item.external_attr >> 16):
                raise ValueError("Chemin non sûr dans une roue Python.")
            if item.is_dir() or not item.filename.startswith(prefix):
                continue
            relative = item.filename[len(prefix):]
            if not relative:
                continue
            target = destination / relative
            target.parent.mkdir(parents=True, exist_ok=True)
            with source.open(item) as content, target.open("wb") as output:
                shutil.copyfileobj(content, output)


def bootstrap(manifest: dict, offline: bool) -> Path:
    if sys.version_info[:2] != (3, 12):
        raise ValueError("Cette préparation épinglée exige Python 3.12 (ABI cp312).")
    directory = CACHE / "venv"
    python = directory / "bin" / "python"
    if not python.is_file():
        venv.EnvBuilder(with_pip=False).create(directory)
    # Works on Debian installations without ensurepip; never touches system pip.
    site = directory / "lib" / "python3.12" / "site-packages"
    wheel = fetch(manifest["runtime"]["bootstrapPip"], offline)
    checked_extract(wheel, site)
    return python


def host_profile() -> str:
    machine = platform.machine()
    if sys.platform == "darwin" and machine in {"arm64", "x86_64"}:
        return f"macos-{machine}"
    if sys.platform == "linux" and machine == "x86_64":
        return "linux-x86_64"
    raise ValueError("Hôte non pris en charge : utilisez Python 3.12 sous Linux x86_64 ou macOS arm64/x86_64.")


def runtime_site(arch: str) -> Path:
    if arch == "host":
        return CACHE / "venv" / "lib" / "python3.12" / "site-packages"
    runtime = RUNTIME_DIR / arch / "python"
    if not (runtime / "lib" / "python3.12" / "encodings" / "__init__.py").is_file():
        raise ValueError(f"Runtime macOS absent. Exécutez d’abord python3 apps/macos/tools/prepare-python.py --arch {arch}.")
    return runtime / "lib" / "python3.12" / "site-packages"


def runtime_wheels(manifest: dict, platform_name: str, profiles: list[str]) -> list[dict]:
    wheels = {w["filename"]: w for w in manifest["runtime"]["profiles"][platform_name]}
    for profile in profiles:
        reason = manifest["runtime"]["unsupportedProfiles"].get(profile, {}).get(platform_name)
        if reason:
            raise ValueError(reason)
        for wheel in manifest["runtime"]["profileAdditions"].get(profile, {}).get(platform_name, []):
            wheels[wheel["filename"]] = wheel
    return list(wheels.values())


def read_receipt(site: Path, platform_name: str) -> dict | None:
    path = site / "sillage-syntax-receipt.json"
    if not path.is_file():
        return None
    receipt = json.loads(path.read_text("utf-8"))
    if receipt["profile"] != platform_name or receipt["python"] != "3.12":
        raise ValueError("Le reçu syntaxique appartient à une autre plateforme.")
    # The old receipt owns exactly the balanced base. Migrate only during an
    # explicit preparation and retain a byte-for-byte copy in the ignored cache.
    if receipt.get("schemaVersion", 1) == 1:
        receipt["analysisProfiles"] = ["balanced"]
    elif receipt["schemaVersion"] != 2:
        raise ValueError("Version de reçu syntaxique inconnue.")
    if not receipt["analysisProfiles"] or any(p not in {"accurate", "balanced"} for p in receipt["analysisProfiles"]):
        raise ValueError("Profils inconnus dans le reçu syntaxique.")
    for name in receipt["files"]:
        relative = PurePosixPath(name)
        if relative.is_absolute() or ".." in relative.parts or "\\" in name or not name:
            raise ValueError("Chemin invalide dans le précédent reçu syntaxique.")
    return receipt


def verify_files(directory: Path, files: dict) -> None:
    for name, expected in files.items():
        relative = PurePosixPath(name)
        if relative.is_absolute() or ".." in relative.parts or "\\" in name:
            raise ValueError("Chemin invalide dans le reçu de préparation.")
        path = directory / name
        if not path.is_file() or digest(path) != expected:
            raise ValueError(f"Ressource syntaxique absente ou altérée : {path}")


def install_runtime(target: Path, site: Path, previous: dict | None, receipt: dict) -> None:
    """Publish staged wheels, restoring the preceding files on copy/hash failure."""
    old_files = set(previous["files"]) if previous else set()
    new_files = set(receipt["files"])
    # Do not overwrite a package owned by another runtime preparer.
    for name in new_files - old_files:
        path = site / name
        if path.exists() and (not path.is_file() or digest(path) != receipt["files"][name]):
            raise ValueError(f"Fichier du runtime non géré par le reçu syntaxique : {path}")
    previous_receipt = site / "sillage-syntax-receipt.json"
    temporary_receipt = site / "sillage-syntax-receipt.json.part"
    site.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix=".syntax-rollback-", dir=site.parent) as temporary:
        backup = Path(temporary)
        moved = []
        copying = False
        try:
            for name in sorted(old_files | new_files):
                path = site / name
                if path.is_file():
                    saved = backup / name
                    saved.parent.mkdir(parents=True, exist_ok=True)
                    path.rename(saved)
                    moved.append(name)
            copying = True
            shutil.copytree(target, site, dirs_exist_ok=True)
            verify_files(site, receipt["files"])
            temporary_receipt.write_text(json.dumps(receipt, indent=2) + "\n", "utf-8")
            temporary_receipt.replace(previous_receipt)
        except BaseException:
            if copying:
                for name in new_files:
                    (site / name).unlink(missing_ok=True)
            for name in moved:
                saved = backup / name
                path = site / name
                path.parent.mkdir(parents=True, exist_ok=True)
                saved.replace(path)
            raise
        finally:
            temporary_receipt.unlink(missing_ok=True)
    # Remove empty obsolete dist-info directories; keep unrelated files/pyc.
    directories = {parent for name in old_files for parent in (site / name).parents if parent != site and site in parent.parents}
    for directory in sorted(directories, key=lambda p: len(p.parts), reverse=True):
        try:
            directory.rmdir()
        except OSError:
            pass


def verify(manifest: dict, arch: str, model_dir: Path, profile: str) -> dict:
    platform_name = host_profile() if arch == "host" else f"macos-{arch}"
    runtime_wheels(manifest, platform_name, [profile])  # Reject unsupported before I/O.
    verify_files(model_dir, manifest["models"][profile]["files"])
    site = runtime_site(arch)
    receipt = read_receipt(site, platform_name)
    if receipt is None or profile not in receipt["analysisProfiles"]:
        raise ValueError(f"Runtime du profil {profile} non préparé.")
    wheels = runtime_wheels(manifest, platform_name, receipt["analysisProfiles"])
    expected_wheels = {w["filename"]: w["sha256"] for w in wheels}
    if receipt["wheels"] != expected_wheels:
        raise ValueError("Le runtime syntaxique ne correspond pas au manifeste.")
    verify_files(site, receipt["files"])
    return receipt


def prepare(manifest: dict, arch: str, model_dir: Path, offline: bool, profile: str) -> dict:
    platform_name = host_profile() if arch == "host" else f"macos-{arch}"
    runtime_wheels(manifest, platform_name, [profile])
    site = runtime_site(arch) if arch != "host" else None
    python = bootstrap(manifest, offline)
    site = site or runtime_site(arch)
    previous = read_receipt(site, platform_name)
    if previous:
        expected = runtime_wheels(manifest, platform_name, previous["analysisProfiles"])
        if previous["wheels"] != {w["filename"]: w["sha256"] for w in expected}:
            raise ValueError("Le précédent reçu syntaxique ne correspond pas aux roues épinglées.")
    profiles = sorted(set((previous["analysisProfiles"] if previous else ["balanced"]) + [profile]))
    wheels = runtime_wheels(manifest, platform_name, profiles)
    model = manifest["models"][profile]
    archive = fetch(model, offline)
    CACHE.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix="prepare-", dir=CACHE) as temporary:
        staging = Path(temporary)
        candidate = staging / "model"
        checked_extract(archive, candidate, model["wheelPrefix"])
        verify_files(candidate, model["files"])
        archives = [fetch(wheel, offline) for wheel in wheels]
        target = staging / "site-packages"
        command = [str(python), "-I", "-m", "pip", "install", "--disable-pip-version-check",
                   "--no-index", "--no-deps", "--no-compile", "--only-binary=:all:", "--target", str(target)]
        if arch != "host":
            command += ["--platform", f"macosx_14_0_{arch}", "--python-version", "312",
                        "--implementation", "cp", "--abi", "cp312"]
        command += [str(path) for path in archives]
        environment = os.environ.copy()
        for key in ("PYTHONHOME", "PYTHONPATH"):
            environment.pop(key, None)
        subprocess.run(command, check=True, env=environment, stdout=sys.stderr)
        # CLI entry points carry the preparation Python path and are unnecessary
        # for inference; omit them rather than ship misleading executable scripts.
        shutil.rmtree(target / "bin", ignore_errors=True)
        files = {p.relative_to(target).as_posix(): digest(p) for p in sorted(target.rglob("*")) if p.is_file()}
        # Remove files installed by the preceding syntax preparation, including
        # old dist-info directories, without disturbing unrelated runtime files.
        previous_receipt = site / "sillage-syntax-receipt.json"
        if previous:
            backup = CACHE / "receipts" / platform_name
            backup.mkdir(parents=True, exist_ok=True)
            receipt_hash = digest(previous_receipt)
            shutil.copy2(previous_receipt, backup / f"{receipt_hash}.json")
        receipt = {"schemaVersion": 2, "profile": platform_name, "analysisProfiles": profiles,
                   "python": "3.12", "engine": "spaCy 3.8.7",
                   "wheels": {w["filename"]: w["sha256"] for w in wheels}, "files": files}
        install_runtime(target, site, previous, receipt)
        # Publish only after every download, wheel installation and hash check
        # succeeded. Keep the preceding model until the replacement is ready.
        model_dir.parent.mkdir(parents=True, exist_ok=True)
        with tempfile.TemporaryDirectory(prefix=".syntax-model-", dir=model_dir.parent) as model_staging:
            replacement = Path(model_staging) / "model"
            shutil.copytree(candidate, replacement)
            old = Path(model_staging) / "previous"
            if model_dir.exists():
                model_dir.rename(old)
            try:
                replacement.rename(model_dir)
            except BaseException:
                if old.exists():
                    old.rename(model_dir)
                raise
    return verify(manifest, arch, model_dir, profile)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--arch", choices=["host", "arm64", "x86_64"], default="host")
    parser.add_argument("--profile", choices=["accurate", "balanced"], default="accurate")
    parser.add_argument("--model-dir", type=Path,
                        help="Destination des poids (défaut : SILLAGE_DATA_HOME/.cache/syntax/models/PROFIL)")
    parser.add_argument("--offline", action="store_true", help="Réutiliser seulement les archives vérifiées du cache")
    parser.add_argument("--verify", action="store_true", help="Vérifier les poids et paquets installés sans réseau")
    parser.add_argument("--smoke", action="store_true", help="Exécuter réellement le parseur sur l’hôte compatible")
    args = parser.parse_args()
    try:
        manifest = json.loads(MANIFEST.read_text("utf-8"))
        model_dir = args.model_dir or CACHE / "models" / args.profile
        # Retain read-only verification of a preceding balanced preparation.
        if args.verify and args.model_dir is None and args.profile == "balanced" and not model_dir.exists() and (CACHE / "model").is_dir():
            model_dir = CACHE / "model"
        receipt = verify(manifest, args.arch, model_dir, args.profile) if args.verify else prepare(manifest, args.arch, model_dir, args.offline, args.profile)
        if args.smoke:
            target_profile = host_profile() if args.arch == "host" else f"macos-{args.arch}"
            if host_profile() != target_profile:
                raise ValueError("Les roues Mac préparées ne peuvent pas être exécutées sur cet hôte. Vérifiez le bundle sur un Mac de l’architecture cible.")
            python = CACHE / "venv" / "bin" / "python" if args.arch == "host" else RUNTIME_DIR / args.arch / "python/bin/python3"
            sys.path.insert(0, str(ROOT / "engine"))
            from sillage.syntax import _offline_environment
            from sillage.syntax import PROFILES
            result = subprocess.run([str(python), "-I", str(ROOT / "engine/sillage/syntax.py"), "--worker", str(model_dir.resolve()), args.profile],
                                    input=json.dumps({"text": "Le chat mange une souris."}), text=True,
                                    capture_output=True, timeout=PROFILES[args.profile]["timeout"], env=_offline_environment(), check=True)
            value = json.loads(result.stdout)
            if not value["available"] or not value["sentences"]:
                raise ValueError(value.get("message") or "Le test réel du parseur a échoué.")
            print(json.dumps(value, ensure_ascii=False))
        print(f"Syntaxe vérifiée : {args.profile}, {receipt['profile']}, {len(receipt['wheels'])} roues épinglées, {model_dir}")
        return 0
    except (OSError, ValueError, KeyError, subprocess.SubprocessError, zipfile.BadZipFile) as error:
        parser.exit(1, f"Syntaxe : {error}\n")


if __name__ == "__main__":
    raise SystemExit(main())
