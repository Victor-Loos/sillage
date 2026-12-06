#!/usr/bin/env python3
"""Download a pinned, relocatable CPython runtime for the macOS application.

This is a build-time operation only. No download runs from the application.
Can prepare either Mac architecture from Linux. Standard library only.
"""
import argparse
import hashlib
import json
import os
from pathlib import Path
import platform
import shutil
import struct
import sys
import tarfile
import tempfile
import urllib.request

ROOT = Path(__file__).resolve().parents[3]
DATA_HOME = Path(os.environ.get("SILLAGE_DATA_HOME", ROOT.parent / "sillage-data")).expanduser().resolve()
RELEASE = "20261021"
VERSION = "3.12.15"
BUILDS = {
    "arm64": ("aarch64", "7b8d00b751db21cea87dc551a8f8165147c5fbc5251d5537d7e5497dde00a219"),
    "x86_64": ("x86_64", "f12e0504397683d6be0745ffd4c39ef45a455cec169adf35c628840d06133773"),
}


def validate_runtime(directory: Path, arch: str) -> bool:
    """Check the files needed at launch, including their actual Mach-O CPU type."""
    expected_cpu = {"arm64": 0x0100000C, "x86_64": 0x01000007}[arch]
    try:
        for relative in ("bin/python3", "lib/libpython3.12.dylib"):
            path = directory / relative
            if not path.resolve().is_relative_to(directory.resolve()) or not os.access(path, os.X_OK):
                return False
            with path.open("rb") as source:
                header = source.read(8)
            if len(header) != 8 or struct.unpack("<II", header) != (0xFEEDFACF, expected_cpu):
                return False
        return (directory / "lib/python3.12/encodings/__init__.py").is_file()
    except OSError:
        return False


def main():
    if sys.version_info < (3, 12):
        raise SystemExit("Python 3.12 ou ultérieur est nécessaire pour préparer le runtime.")
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--arch", choices=BUILDS, default="arm64" if platform.machine() in ("arm64", "aarch64") else "x86_64")
    parser.add_argument("--verify", action="store_true", help="Vérifier uniquement le runtime préparé, sans téléchargement ni écriture.")
    args = parser.parse_args()
    machine, expected = BUILDS[args.arch]
    destination = DATA_HOME / "tools/runtime" / args.arch / "python"
    name = f"cpython-{VERSION}+{RELEASE}-{machine}-apple-darwin-install_only_stripped.tar.gz"
    url = f"https://github.com/astral-sh/python-build-standalone/releases/download/{RELEASE}/{name.replace('+', '%2B')}"
    provenance = f"CPython {VERSION}\npython-build-standalone {RELEASE}\n{url}\nSHA256 {expected}\n"
    manifest = {"version": VERSION, "release": RELEASE, "arch": args.arch, "sha256": expected, "url": url}
    marker = destination / ".sillage-runtime.json"
    try:
        recorded = json.loads(marker.read_text(encoding="utf-8"))
    except (OSError, ValueError):
        recorded = None
    source_record = destination.parent / "runtime-source.txt"
    # Migrate a runtime prepared by the previous tool without downloading it again.
    try:
        legacy_match = source_record.read_text(encoding="utf-8") == provenance
    except OSError:
        legacy_match = False
    if (recorded == manifest or (recorded is None and legacy_match)) and validate_runtime(destination, args.arch):
        if args.verify:
            print(f"Runtime vérifié : {destination}")
            return
        marker.write_text(json.dumps(manifest, indent=2) + "\n", encoding="utf-8")
        (destination / "SILLAGE-RUNTIME-SOURCE.txt").write_text(provenance, encoding="utf-8")
        print(f"Runtime vérifié : {destination}")
        return
    if args.verify:
        raise SystemExit("Runtime macOS absent ou invalide ; préparez-le avec apps/macos/tools/prepare-python.py --arch " + args.arch)
    destination.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix="sillage-python-", dir=destination.parent) as tmp:
        archive = Path(tmp) / "python.tar.gz"
        print(f"Téléchargement du runtime macOS {args.arch}…", flush=True)
        request = urllib.request.Request(url, headers={"User-Agent": "Sillage-build/0.1"})
        digest = hashlib.sha256()
        with urllib.request.urlopen(request, timeout=90) as response, archive.open("wb") as target:
            while chunk := response.read(1024 * 1024):
                digest.update(chunk)
                target.write(chunk)
        if digest.hexdigest() != expected:
            raise SystemExit("Somme SHA-256 du runtime incorrecte ; archive abandonnée.")
        extraction = Path(tmp) / "extract"
        extraction.mkdir()
        with tarfile.open(archive, "r:gz") as bundle:
            bundle.extractall(extraction, filter="data")
        candidate = extraction / "python"
        if not validate_runtime(candidate, args.arch):
            raise SystemExit("Archive CPython incomplète ou architecture incorrecte.")
        (candidate / ".sillage-runtime.json").write_text(json.dumps(manifest, indent=2) + "\n", encoding="utf-8")
        (candidate / "SILLAGE-RUNTIME-SOURCE.txt").write_text(provenance, encoding="utf-8")
        previous = Path(tmp) / "previous"
        had_previous = destination.exists() or destination.is_symlink()
        if had_previous:
            destination.rename(previous)
        try:
            candidate.rename(destination)
        except OSError:
            if had_previous:
                previous.rename(destination)
            raise
    source_record.write_text(provenance, encoding="utf-8")
    print(f"Runtime prêt : {destination}")


if __name__ == "__main__":
    main()
