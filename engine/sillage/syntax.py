"""Real French dependency parsing, offline and isolated from the JSONL engine.

Only tools/prepare-syntax.py may fetch artifacts. Each analysis uses one short
lived CPU worker: timeout/termination releases the model and native libraries.
"""
from __future__ import annotations

from contextlib import redirect_stdout
import importlib.metadata
import importlib.util
import json
import os
from pathlib import Path
import subprocess
import sys
import threading

if not __package__:
    sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from sillage.paths import ROOT, DEFAULT_DATA_DIR, RESOURCE_DIR, PREPARED_DATA_DIR, CACHE_DIR, IS_SOURCE
PROFILES = {
    "accurate": {"model": "fr_dep_news_trf-3.8.0", "name": "dep_news_trf",
                 "timeout": 120, "cpu": (110, 115), "addressGiB": 8},
    "balanced": {"model": "fr_core_news_md-3.8.0", "name": "core_news_md",
                 "timeout": 45, "cpu": (35, 40), "addressGiB": 4},
}
MODEL = PROFILES["accurate"]["model"]
ENGINE = "spaCy 3.8.7"
MAX_UTF16 = 12_000
MAX_TOKENS = 4_000
MAX_SENTENCES = 512
_ANALYSIS_LOCK = threading.Lock()


class SyntaxAnalysisError(ValueError):
    def __init__(self, message: str, code: str = "INVALID_PARAMS"):
        super().__init__(message)
        self.code = code


def _validate_text(text: str) -> None:
    if not isinstance(text, str):
        raise SyntaxAnalysisError("text doit être une chaîne.")
    if len(text) > MAX_UTF16:
        raise SyntaxAnalysisError("L’analyse syntaxique est limitée à 12 000 unités UTF-16 ; sélectionnez un extrait.")
    if any(0xD800 <= ord(c) <= 0xDFFF for c in text):
        raise SyntaxAnalysisError("text contient un caractère Unicode isolé invalide.")
    if len(text.encode("utf-16-le")) // 2 > MAX_UTF16:
        raise SyntaxAnalysisError("L’analyse syntaxique est limitée à 12 000 unités UTF-16 ; sélectionnez un extrait.")


def _validate_profile(profile: str) -> None:
    if not isinstance(profile, str) or profile not in PROFILES:
        raise SyntaxAnalysisError("Profil syntaxique inconnu ; choisissez accurate ou balanced.")


def _result(*, available: bool, profile: str = "accurate", message: str | None = None, sentences=None) -> dict:
    return {"available": available, "engine": ENGINE, "model": PROFILES[profile]["model"],
            "message": message, "sentences": sentences or []}


def _model_path(data_dir=None, profile: str = "accurate") -> Path:
    _validate_profile(profile)
    directory = Path(data_dir) if data_dir is not None else DEFAULT_DATA_DIR
    bundled = directory / "Syntax"
    # A custom/bundled data directory never reads models from another install.
    if bundled.is_dir() or not IS_SOURCE or directory.resolve() not in {RESOURCE_DIR.resolve(), PREPARED_DATA_DIR.resolve()}:
        canonical = bundled / "models" / profile
        legacy = bundled / "model"
    else:
        canonical = CACHE_DIR / "syntax" / "models" / profile
        legacy = CACHE_DIR / "syntax" / "model"
    # Read-only compatibility for the preceding balanced preparation. Accurate
    # never consults this path and each worker checks the exact model identity.
    return legacy if profile == "balanced" and not canonical.is_dir() and legacy.is_dir() else canonical


def _runtime_python() -> Path:
    # In the app, dependencies reside in the embedded CPython site-packages.
    if importlib.util.find_spec("spacy") is not None:
        return Path(sys.executable)
    prepared = CACHE_DIR / "syntax" / "venv" / "bin" / "python"
    return prepared if prepared.is_file() else Path(sys.executable)


def _offline_environment() -> dict:
    environment = os.environ.copy()
    for key in ("PYTHONHOME", "PYTHONPATH", "PYTHONSTARTUP"):
        environment.pop(key, None)
    environment.update({"HF_HUB_OFFLINE": "1", "TRANSFORMERS_OFFLINE": "1",
                        "HF_DATASETS_OFFLINE": "1", "HF_HUB_DISABLE_TELEMETRY": "1",
                        "PYTHONNOUSERSITE": "1", "TOKENIZERS_PARALLELISM": "false",
                        "OMP_NUM_THREADS": "1", "OPENBLAS_NUM_THREADS": "1",
                        "BLIS_NUM_THREADS": "1",
                        "MKL_NUM_THREADS": "1", "VECLIB_MAXIMUM_THREADS": "1",
                        "NUMEXPR_NUM_THREADS": "1", "TORCH_NUM_THREADS": "1",
                        "CUDA_VISIBLE_DEVICES": "", "PYTORCH_ENABLE_MPS_FALLBACK": "0"})
    return environment


def analyze_syntax(text: str, data_dir=None, profile: str = "accurate") -> dict:
    """Return the public syntax result; offsets refer to the unchanged input.

    Invalid input raises SyntaxAnalysisError (French, INVALID_PARAMS). Missing
    model/runtime, timeout and parser failures return available=False with no
    synthetic tokens. Model/native memory is released when the worker exits.
    """
    _validate_profile(profile)
    _validate_text(text)
    model = _model_path(data_dir, profile)
    timeout = PROFILES[profile]["timeout"]
    if not all((model / name).is_file() for name in ("config.cfg", "meta.json", "tokenizer")):
        return _result(profile=profile, available=False, message=f"Modèle syntaxique {profile} absent. Préparez tools/prepare-syntax.py --profile {profile} avant de construire l’application.")
    if not _ANALYSIS_LOCK.acquire(blocking=False):
        return _result(profile=profile, available=False, message="Une analyse syntaxique est déjà en cours.")
    try:
        # Popen + finally also handles KeyboardInterrupt from server shutdown.
        process = subprocess.Popen(
            [str(_runtime_python()), "-I", str(Path(__file__).resolve()), "--worker", str(model.resolve()), profile],
            stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
            encoding="utf-8", env=_offline_environment(),
        )
        try:
            output, _errors = process.communicate(json.dumps({"text": text}, ensure_ascii=True), timeout=timeout)
        except subprocess.TimeoutExpired:
            return _result(profile=profile, available=False, message=f"L’analyse syntaxique a dépassé le délai de {timeout} secondes ; sélectionnez un extrait plus court.")
        finally:
            if process.poll() is None:
                process.kill()
            process.wait()
            for pipe in (process.stdin, process.stdout, process.stderr):
                if pipe is not None:
                    pipe.close()
        if process.returncode != 0 or len(output) > 8_000_000:
            return _result(profile=profile, available=False, message="Le moteur syntaxique local n’a pas pu terminer l’analyse. Vérifiez sa préparation.")
        value = json.loads(output)
        if not isinstance(value, dict) or set(value) != {"available", "engine", "model", "message", "sentences"}:
            raise ValueError("Réponse syntaxique invalide")
        if value["model"] != PROFILES[profile]["model"] or value["engine"] != ENGINE:
            raise ValueError("Le worker a répondu pour un autre profil.")
        return value
    except (OSError, ValueError, subprocess.SubprocessError):
        return _result(profile=profile, available=False, message="Runtime syntaxique indisponible. Préparez spaCy pour le Python et l’architecture de cette installation.")
    finally:
        _ANALYSIS_LOCK.release()


def _serialize_doc(doc, text: str) -> list[dict]:
    """Convert spaCy character offsets without normalization or guessed matches."""
    offsets = [0]
    for character in text:
        offsets.append(offsets[-1] + (2 if ord(character) > 0xFFFF else 1))
    sentences = []
    for sentence in doc.sents:
        if len(sentences) >= MAX_SENTENCES:
            raise SyntaxAnalysisError("Le texte dépasse la limite de 512 phrases.")
        if sentence.text != text[sentence.start_char:sentence.end_char]:
            raise ValueError("La phrase ne correspond pas au texte source.")
        ids = {token.i: i + 1 for i, token in enumerate(sentence)}
        tokens = []
        for token in sentence:
            start, end = token.idx, token.idx + len(token.text)
            aligned = 0 <= start <= end <= len(text) and text[start:end] == token.text
            if token.head.i != token.i and token.head.i not in ids:
                raise ValueError("Une dépendance sort de sa phrase.")
            tokens.append({"id": ids[token.i], "form": token.text,
                           "lemma": token.lemma_ or "_", "upos": token.pos_ or "_",
                           "xpos": token.tag_ or "_", "features": str(token.morph) or "_",
                           "head": 0 if token.head.i == token.i else ids[token.head.i],
                           "relation": "root" if token.dep_ == "ROOT" else (token.dep_ or "_"),
                           "start": offsets[start] if aligned else None,
                           "length": offsets[end] - offsets[start] if aligned else None})
        sentences.append({"id": len(sentences), "start": offsets[sentence.start_char],
                          "length": offsets[sentence.end_char] - offsets[sentence.start_char],
                          "text": sentence.text, "tokens": tokens})
    return sentences


def _prohibit_network(event, args):
    if event in {"socket.connect", "socket.connect_ex", "socket.getaddrinfo", "socket.gethostbyname",
                 "socket.gethostbyaddr", "socket.sendto", "urllib.Request", "http.client.connect"}:
        raise OSError("Le moteur syntaxique fonctionne exclusivement hors ligne.")
    # Block creation too, including UDP; local Unix sockets remain possible.
    if event == "socket.__new__" and args[1] in {2, 10}:
        raise OSError("Le moteur syntaxique fonctionne exclusivement hors ligne.")


def _worker(text: str, model: Path, profile: str = "accurate") -> dict:
    _validate_profile(profile)
    _validate_text(text)
    settings = PROFILES[profile]
    metadata = json.loads((model / "meta.json").read_text("utf-8"))
    if (metadata.get("lang"), metadata.get("name"), metadata.get("version")) != ("fr", settings["name"], "3.8.0"):
        return _result(profile=profile, available=False, message="Le modèle syntaxique ne correspond pas au profil français épinglé.")
    import resource
    resource.setrlimit(resource.RLIMIT_CPU, settings["cpu"])
    if sys.platform == "linux":
        # Torch reserves native address space even for balanced when the shared
        # runtime includes it. This is a virtual-space limit, not a RAM claim.
        cap = settings["addressGiB"] * 1024**3
        resource.setrlimit(resource.RLIMIT_AS, (cap, cap))
    sys.addaudithook(_prohibit_network)
    if profile == "accurate":
        expected = {"torch": "2.6.0", "spacy-curated-transformers": "0.3.1",
                    "curated-transformers": "0.1.1", "curated-tokenizers": "0.0.9"}
        for name, version in expected.items():
            try:
                installed = importlib.metadata.version(name).split("+")[0]
            except importlib.metadata.PackageNotFoundError:
                installed = None
            if installed != version:
                return _result(profile=profile, available=False,
                               message=f"Dépendance du profil accurate absente ou incompatible : {name} {version}. Préparez tools/prepare-syntax.py --profile accurate.")
        import torch
        torch.set_num_threads(1)
        torch.set_num_interop_threads(1)
    try:
        import spacy
    except ImportError:
        return _result(profile=profile, available=False, message="spaCy est absent du runtime local. Exécutez tools/prepare-syntax.py pendant la préparation.")
    if spacy.__version__ != "3.8.7":
        return _result(profile=profile, available=False, message="La version de spaCy ne correspond pas à la version préparée (3.8.7).")
    spacy.require_cpu()
    # Lower the original GPU-oriented window batch (384) to four CPU windows.
    # Weights, tokenization, window/stride and trained dependencies are unchanged.
    config = {"components.transformer.model.with_spans.batch_size": 4} if profile == "accurate" else {}
    # spacy.load/from_disk restores the serialized encoder and piece tokenizer;
    # nlp.initialize() would invoke the training-only HF loaders: never call it.
    nlp = spacy.load(model, exclude=["ner", "senter"], config=config)
    if nlp.meta.get("lang") != "fr" or nlp.meta.get("version") != "3.8.0" or nlp.meta.get("name") != settings["name"]:
        return _result(profile=profile, available=False, message="Le modèle syntaxique ne correspond pas au profil français épinglé.")
    if not nlp.has_pipe("parser") or (profile == "accurate" and not nlp.has_pipe("transformer")):
        return _result(profile=profile, available=False, message="Le modèle syntaxique ne contient pas les composants entraînés attendus.")
    nlp.max_length = MAX_UTF16
    if not text.strip():
        return _result(profile=profile, available=True)
    doc = nlp.make_doc(text)
    if len(doc) > MAX_TOKENS:
        return _result(profile=profile, available=False, message="Le texte dépasse la limite de 4 000 unités lexicales ; sélectionnez un extrait.")
    for _, component in nlp.pipeline:
        doc = component(doc)
    return _result(profile=profile, available=True, sentences=_serialize_doc(doc, text))


if __name__ == "__main__":
    if len(sys.argv) != 4 or sys.argv[1] != "--worker" or sys.argv[3] not in PROFILES:
        raise SystemExit("Ce module est appelé par le moteur local de Sillage avec son profil explicite.")
    selected_profile = sys.argv[3]
    try:
        request = json.loads(sys.stdin.read(100_000))
        with redirect_stdout(sys.stderr):
            response = _worker(request["text"], Path(sys.argv[2]), selected_profile)
    except SyntaxAnalysisError as error:
        response = _result(profile=selected_profile, available=False, message=str(error))
    except Exception:
        response = _result(profile=selected_profile, available=False, message=f"Le modèle syntaxique {selected_profile} local est incomplet ou incompatible ; relancez sa préparation.")
    print(json.dumps(response, ensure_ascii=True, allow_nan=False))
