#!/usr/bin/env python3
"""Install the pinned, unmodified official Grammalecte Python distribution.

No pip dependency and no download during application use. Run --verify in CI or
before packaging. The archive hash pins the reviewed release, not a signature.
"""
from __future__ import annotations

import argparse
import hashlib
import json
import sys
from pathlib import Path, PurePosixPath
import shutil
import stat
import tempfile
import urllib.request
import zipfile

VERSION = "2.3.0"
URL = "https://www.grammalecte.net/zip/Grammalecte-fr-v2.3.0.zip"
SHA256 = "aaa4219704857778038ecc1db18f6a907994c0125b8e762dcecc69130280684f"
# Canonical list of every file in the pinned archive, independently of the
# editable receipt. A missing receipt entry must not hide a missing module.
FILES_SHA256 = "716342fbd16174fd212f1b129e3b5752ad2a269dd95f052bcd1a6f79797c1347"
ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "engine"))
from sillage.paths import CACHE_DIR
DEFAULT_VENDOR = ROOT / "engine" / "vendor"


def digest(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


def verify(destination: Path) -> dict:
    manifest = json.loads((destination / "grammalecte-manifest.json").read_text("utf-8"))
    if manifest["version"] != VERSION or manifest["sha256"] != SHA256:
        raise ValueError("La version ou l’empreinte de Grammalecte ne correspond pas à la version épinglée.")
    files = manifest.get("files")
    if (not isinstance(files, dict) or
            hashlib.sha256(json.dumps(files, sort_keys=True, separators=(",", ":")).encode()).hexdigest() != FILES_SHA256):
        raise ValueError("La liste des fichiers Grammalecte est incomplète ou altérée.")
    for name, expected in manifest["files"].items():
        path = PurePosixPath(name)
        if path.is_absolute() or ".." in path.parts:
            raise ValueError("Chemin invalide dans le manifeste.")
        if digest(destination / name) != expected:
            raise ValueError(f"Fichier Grammalecte altéré : {name}")
    return manifest


def prepare(destination: Path, archive: Path | None = None) -> dict:
    destination.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix="sillage-engine-") as directory:
        staging = Path(directory)
        download = staging / "grammalecte.zip"
        if archive:
            shutil.copyfile(archive, download)
        else:
            request = urllib.request.Request(URL, headers={"User-Agent": "Sillage-engine-preparation/1"})
            with urllib.request.urlopen(request, timeout=60) as response, download.open("wb") as output:
                shutil.copyfileobj(response, output, length=1024 * 1024)
        if digest(download) != SHA256:
            raise ValueError("Échec de vérification SHA-256 de l’archive Grammalecte.")
        extracted = staging / "extracted"
        with zipfile.ZipFile(download) as source:
            if sum(info.file_size for info in source.infolist()) > 200_000_000:
                raise ValueError("Archive trop volumineuse.")
            for info in source.infolist():
                path = PurePosixPath(info.filename)
                if path.is_absolute() or ".." in path.parts or "\\" in info.filename:
                    raise ValueError("Chemin non sûr dans l’archive.")
                if stat.S_ISLNK(info.external_attr >> 16):
                    raise ValueError("Lien symbolique interdit dans l’archive.")
            source.extractall(extracted)
        required = ["LICENSE.txt", "LICENSE.fr.txt", "grammalecte/fr/gc_engine.py",
                    "grammalecte/fr/conj.py", "grammalecte/graphspell/_dictionaries/fr-classic.json"]
        if not all((extracted / name).is_file() for name in required):
            raise ValueError("Distribution Grammalecte incomplète.")
        files = {}
        for source in sorted(extracted.rglob("*")):
            if source.is_file():
                relative = source.relative_to(extracted).as_posix()
                files[relative] = digest(source)
                target = destination / relative
                target.parent.mkdir(parents=True, exist_ok=True)
                shutil.copyfile(source, target)
        archived = CACHE_DIR / "grammalecte" / f"Grammalecte-fr-v{VERSION}.zip"
        archived.parent.mkdir(parents=True, exist_ok=True)
        if download.resolve() != archived.resolve():
            shutil.copyfile(download, archived)
        manifest = {"name": "Grammalecte", "version": VERSION, "url": URL,
                    "sha256": SHA256, "license": "GPL-3.0", "files": files}
        target = destination / "grammalecte-manifest.json"
        temporary = target.with_suffix(".tmp")
        temporary.write_text(json.dumps(manifest, ensure_ascii=False, indent=2) + "\n", "utf-8")
        temporary.replace(target)
    return verify(destination)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--verify", action="store_true", help="Vérifier les fichiers déjà embarqués, sans réseau")
    parser.add_argument("--vendor-dir", type=Path, default=DEFAULT_VENDOR)
    parser.add_argument("--archive", type=Path, help="Installer depuis une archive locale vérifiée")
    args = parser.parse_args()
    try:
        manifest = verify(args.vendor_dir) if args.verify else prepare(args.vendor_dir, args.archive)
    except (OSError, ValueError, KeyError, zipfile.BadZipFile) as error:
        parser.exit(1, f"Grammalecte : {error}\n")
    print(f"Grammalecte {manifest['version']} vérifié ({len(manifest['files'])} fichiers, GPL-3.0).")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
