#!/usr/bin/env python3
"""Prepare pinned Ministral weights and notices; never called by the app.

Standard library only. Transfers use bounded buffers, keep resumable .part
files, and publish a model only after size, SHA-256 and GGUF validation.
--verify is entirely offline and checks the pins, not just the manifest.
"""
from __future__ import annotations

import argparse
from dataclasses import dataclass
import fcntl
import hashlib
import http.client
import json
import os
from pathlib import Path
import re
import shutil
import sys
import time
import urllib.error
import urllib.request

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "engine"))
from sillage.paths import PREPARED_DATA_DIR, MODELS_DIR
REPOSITORY = "mistralai/Ministral-3-8B-Instruct-2512-GGUF"
REVISION = "0102285ad796bd99af90f58de616092e5630e970"
BASE_URL = f"https://huggingface.co/{REPOSITORY}/resolve/{REVISION}"
CHUNK_SIZE = 1024 * 1024


@dataclass(frozen=True)
class Artifact:
    filename: str
    url: str
    size: int
    sha256: str
    gguf: bool = False


MODELS = {
    "Q5_K_M": Artifact("Ministral-3-8B-Instruct-2512-Q5_K_M.gguf",
                       BASE_URL + "/Ministral-3-8B-Instruct-2512-Q5_K_M.gguf", 6059268512,
                       "7a5454127ec772e2389f0e71a77fedb88b83d4366d8a69facd0cfd0898f04d35", True),
    "Q4_K_M": Artifact("Ministral-3-8B-Instruct-2512-Q4_K_M.gguf",
                       BASE_URL + "/Ministral-3-8B-Instruct-2512-Q4_K_M.gguf", 5198911904,
                       "33e7a72cf5e6e2cfc2f2847075acc013d68bba023e35310cef86b5cf8fdca761", True),
}
NOTICES = (
    Artifact("README.upstream.md", BASE_URL + "/README.md", 3165,
             "edf52a7d939a3a7368258e3d81a2c7224134e04a22f820ad6d97ec213be20fd5"),
    Artifact("LICENSE-2.0.txt", "https://www.apache.org/licenses/LICENSE-2.0.txt", 11358,
             "cfc7749b96f63bd31c3c42b5c471bf756814053e847c10f3eb003417bc523d30"),
)
NOTICE = f"""Ministral 3 8B Instruct 2512 GGUF, par Mistral AI
Source officielle : https://huggingface.co/{REPOSITORY}/tree/{REVISION}
Révision : {REVISION}
Licence déclarée dans le README officiel : Apache-2.0.
README.upstream.md est une copie intégrale non modifiée de la model card.
LICENSE-2.0.txt est le texte Apache 2.0 référencé par cette model card.
Le dépôt GGUF à cette révision ne fournit aucun fichier NOTICE ni LICENSE séparé.
Ce fichier décrit la provenance pour Sillage ; ce n’est pas une notice amont.
Les poids quantifiés sont redistribués sans modification par Sillage.
Le projecteur de vision n’est pas utilisé ; la reformulation est textuelle.
"""


def profile(variant: str = "Q5_K_M") -> dict:
    model = MODELS[variant]
    return {
        "id": "m1-16gb", "modelFile": model.filename, "contextSize": 8192,
        "batchSize": 256, "microBatchSize": 128, "timeoutSeconds": 300,
        "temperature": 0.05, "acceleration": "metal",
        "estimatedMemory": {
            "modelBytes": model.size, "processGiB": {"min": 8 if variant == "Q5_K_M" else 7, "max": 11},
            "targetUnifiedGiB": 16, "measured": False,
            "note": "Estimation poids, cache KV et buffers à 8192 tokens ; macOS et les autres applications s’ajoutent. À mesurer sur le Mac cible.",
        },
        "provenance": {
            "repository": REPOSITORY, "revision": REVISION, "quantization": variant,
            "url": model.url, "sizeBytes": model.size, "sha256": model.sha256,
            "license": "Apache-2.0", "modelCardURL": BASE_URL + "/README.md",
        },
    }


def verify_artifact(path: Path, artifact: Artifact) -> dict:
    if path.stat().st_size != artifact.size:
        raise ValueError(f"Taille incorrecte : {path.name} (attendu {artifact.size} octets).")
    digest = hashlib.sha256()
    with path.open("rb") as source:
        header = source.read(4)
        if artifact.gguf and header != b"GGUF":
            raise ValueError(f"En-tête GGUF absent : {path.name}.")
        digest.update(header)
        for block in iter(lambda: source.read(CHUNK_SIZE), b""):
            digest.update(block)
    if digest.hexdigest() != artifact.sha256:
        raise ValueError(f"SHA-256 incorrect : {path.name}.")
    return {"url": artifact.url, "sizeBytes": artifact.size, "sha256": artifact.sha256}


def download(artifact: Artifact, directory: Path, *, attempts: int = 5, timeout: float = 60) -> Path:
    """Resume only validated HTTP byte ranges; always hash the entire result."""
    directory.mkdir(parents=True, exist_ok=True)
    target = directory / artifact.filename
    partial = target.with_name(target.name + ".part")
    if target.exists():
        verify_artifact(target, artifact)
        return target
    for attempt in range(attempts):
        offset = partial.stat().st_size if partial.exists() else 0
        if offset > artifact.size:
            partial.unlink()
            offset = 0
        if offset == artifact.size:
            break
        headers = {"User-Agent": "Sillage-model-preparation/1", "Accept-Encoding": "identity"}
        if offset:
            headers["Range"] = f"bytes={offset}-"
        request = urllib.request.Request(artifact.url, headers=headers)
        try:
            with urllib.request.urlopen(request, timeout=timeout) as response:
                status = response.status
                if status == 206:
                    content_range = response.headers.get("Content-Range", "")
                    match = re.fullmatch(r"bytes (\d+)-(\d+)/(\d+)", content_range)
                    if not match or tuple(map(int, match.groups())) != (offset, artifact.size - 1, artifact.size):
                        raise OSError("Réponse Content-Range incohérente ; aucune donnée ajoutée.")
                elif status == 200:
                    # A server may ignore Range. Restart, never append a full response.
                    offset = 0
                else:
                    raise OSError(f"Statut HTTP inattendu : {status}.")
                if response.headers.get("Content-Encoding", "identity") != "identity":
                    raise OSError("Encodage HTTP incompatible avec une reprise par octets.")
                content_length = response.headers.get("Content-Length")
                if content_length is not None and int(content_length) != artifact.size - offset:
                    raise OSError("Content-Length ne correspond pas à la taille épinglée.")
                transferred = offset
                next_report = time.monotonic() + 15
                with partial.open("ab" if offset else "wb") as output:
                    while True:
                        block = response.read(min(CHUNK_SIZE, artifact.size - transferred + 1))
                        if not block:
                            break
                        if transferred + len(block) > artifact.size:
                            raise ValueError("Téléchargement plus volumineux que la taille épinglée.")
                        output.write(block)
                        transferred += len(block)
                        if time.monotonic() >= next_report:
                            print(f"{artifact.filename} : {transferred}/{artifact.size} octets", file=sys.stderr)
                            next_report = time.monotonic() + 15
                    output.flush()
                    os.fsync(output.fileno())
                if transferred != artifact.size:
                    raise OSError(f"Transfert interrompu à {transferred}/{artifact.size} octets.")
            break
        except (OSError, urllib.error.URLError, http.client.HTTPException) as error:
            if attempt + 1 == attempts:
                raise OSError(f"Téléchargement échoué après {attempts} tentatives ; reprise conservée dans {partial}: {error}") from error
            print(f"Reprise {attempt + 1}/{attempts - 1} : {error}", file=sys.stderr)
            time.sleep(min(2 ** attempt, 8))
    try:
        verify_artifact(partial, artifact)
    except ValueError:
        partial.unlink(missing_ok=True)
        raise
    partial.replace(target)
    return target


def write_json(path: Path, value: dict) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    temporary = path.with_name(path.name + ".part")
    temporary.write_text(json.dumps(value, ensure_ascii=False, indent=2) + "\n", "utf-8")
    temporary.replace(path)


def verify(directory: Path, variant: str = "Q5_K_M") -> dict:
    artifacts = (MODELS[variant], *NOTICES)
    files = {item.filename: verify_artifact(directory / item.filename, item) for item in artifacts}
    if (directory / "NOTICE.txt").read_text("utf-8") != NOTICE:
        raise ValueError("La notice de provenance est absente ou altérée.")
    expected = {"repository": REPOSITORY, "revision": REVISION, "variant": variant,
                "license": "Apache-2.0", "files": files}
    manifest = json.loads((directory / "model-manifest.json").read_text("utf-8"))
    if manifest != expected:
        raise ValueError("Le manifeste ne correspond pas aux fichiers et à la révision épinglés.")
    return manifest


def prepare(directory: Path, variant: str = "Q5_K_M", *, local_model: Path | None = None) -> dict:
    directory.mkdir(parents=True, exist_ok=True)
    with (directory / "prepare.download").open("a") as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError as error:
            raise OSError("Une préparation utilise déjà ce répertoire Models.") from error
        artifact = MODELS[variant]
        if local_model is not None:
            verify_artifact(local_model, artifact)
            target = directory / artifact.filename
            if local_model.resolve() != target.resolve():
                partial = target.with_name(target.name + ".part")
                with local_model.open("rb") as source, partial.open("wb") as output:
                    shutil.copyfileobj(source, output, CHUNK_SIZE)
                verify_artifact(partial, artifact)
                partial.replace(target)
        else:
            download(artifact, directory)
        for notice in NOTICES:
            download(notice, directory)
        (directory / "NOTICE.txt").write_text(NOTICE, "utf-8")
        files = {item.filename: verify_artifact(directory / item.filename, item) for item in (artifact, *NOTICES)}
        manifest = {"repository": REPOSITORY, "revision": REVISION, "variant": variant,
                    "license": "Apache-2.0", "files": files}
        write_json(directory / "model-manifest.json", manifest)
        return manifest


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--variant", choices=MODELS, default="Q5_K_M")
    parser.add_argument("--models-dir", type=Path, default=MODELS_DIR)
    parser.add_argument("--profile", type=Path, default=PREPARED_DATA_DIR / "model-profile.json")
    parser.add_argument("--model-file", type=Path, help="Importer des poids locaux avec les mêmes contrôles")
    parser.add_argument("--verify", action="store_true", help="Vérifier poids, notices et manifeste sans réseau")
    args = parser.parse_args()
    if args.verify and args.model_file:
        parser.error("--verify et --model-file sont incompatibles")
    try:
        if args.verify:
            manifest = verify(args.models_dir, args.variant)
        else:
            manifest = prepare(args.models_dir, args.variant, local_model=args.model_file)
            write_json(args.profile, profile(args.variant))
    except (OSError, ValueError, KeyError, http.client.HTTPException) as error:
        parser.exit(1, f"Modèle : {error}\n")
    print(f"Ministral 3 8B {manifest['variant']} vérifié : taille, SHA-256, GGUF et notices (Apache-2.0).")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
