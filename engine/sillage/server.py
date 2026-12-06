#!/usr/bin/env python3
"""Sillage's sequential JSONL service. stdout contains protocol messages only."""
from __future__ import annotations

import argparse
from contextlib import redirect_stdout
import importlib
import json
import logging
from pathlib import Path
import sys

if not __package__:
    sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from sillage import analysis
from sillage.paths import DEFAULT_DATA_DIR
from sillage.lifecycle import install_shutdown_handlers
from sillage.rewrite import LocalRewriter, RewriteError

LOGGER = logging.getLogger(__name__)
ROOT = Path(__file__).resolve().parents[2]
MAX_REQUEST_BYTES = 2_000_000
MAX_RESPONSE_BYTES = 16 * 1024 * 1024  # Default EngineTransport frame budget, excluding LF.
SEARCH_MODES = frozenset({"prefix", "contains", "rhyme", "anagram", "exact", "suffix", "pattern", "anagram_wildcard"})


class ProtocolError(ValueError):
    def __init__(self, code: str, message: str):
        super().__init__(message)
        self.code = code


class EmptyLexicon:
    """An honest empty result if the optional lexicon module/database is absent."""
    def __init__(self, data_dir: Path, message: str):
        self.path = data_dir / "lexicon.sqlite3"
        self.message = message
        self._db = None

    def status(self):
        return {"entries": 0, "path": str(self.path), "source": self.message}

    def lookup(self, word):
        return {"entries": [], "source": self.message, "totalEntries": 0}

    def search(self, query, *, mode="prefix", limit=30):
        return {"words": [], "totalEntries": 0}

    def conjugate(self, verb):
        return {"verb": verb, "tables": [], "source": self.message}

    def close(self):
        pass


def _string(params: dict, key: str, *, default=None, limit=None) -> str:
    value = params.get(key, default)
    if not isinstance(value, str):
        raise ProtocolError("INVALID_PARAMS", f"{key} doit être une chaîne.")
    if any(0xD800 <= ord(character) <= 0xDFFF for character in value):
        raise ProtocolError("INVALID_PARAMS", f"{key} contient un caractère Unicode isolé invalide.")
    if limit and len(value) > limit:
        raise ProtocolError("INVALID_PARAMS", f"{key} dépasse la limite de {limit} caractères.")
    return value


class EngineServer:
    def __init__(self, data_dir: str | Path | None = None):
        self.data_dir = Path(data_dir or DEFAULT_DATA_DIR).expanduser().resolve()
        self.lexicon = None
        self.guide_module = None
        self._guides_loaded = False
        self.rewriter = LocalRewriter(self.data_dir)
        self.explorer = None

    def _lexicon(self):
        if self.lexicon is None:
            try:
                with redirect_stdout(sys.stderr):
                    module = importlib.import_module("sillage.lexicon")
                    self.lexicon = module.Lexicon(self.data_dir)
            except ModuleNotFoundError as error:
                message = "Module lexical absent." if error.name == "sillage.lexicon" else f"Dépendance lexicale absente : {error.name}."
                LOGGER.warning("%s", message)
                self.lexicon = EmptyLexicon(self.data_dir, message)
            except Exception as error:
                LOGGER.exception("Chargement du lexique impossible")
                self.lexicon = EmptyLexicon(self.data_dir, f"Lexique indisponible : {error}")
        return self.lexicon

    def _guides(self, query: str):
        if not self._guides_loaded:
            self._guides_loaded = True
            try:
                self.guide_module = importlib.import_module("sillage.guides")
            except ModuleNotFoundError as error:
                LOGGER.warning("Guides indisponibles : %s", error)
            except Exception:
                LOGGER.exception("Chargement des guides impossible")
        if self.guide_module is None:
            return {"articles": []}
        # Support the public function exported by the companion guide module.
        for name in ("guides", "get_guides", "search_guides", "search"):
            function = getattr(self.guide_module, name, None)
            if callable(function):
                result = function(query=query, data_dir=self.data_dir)
                return {"articles": result} if isinstance(result, list) else result
        raise ProtocolError("GUIDES_UNAVAILABLE", "Le module des guides ne propose pas d’API compatible.")

    def _explorer(self):
        if self.explorer is None:
            try:
                module = importlib.import_module("sillage.lexical_explorer")
            except ModuleNotFoundError as error:
                raise ProtocolError("EXPLORER_UNAVAILABLE", "Module d’exploration absent ; préparez les ressources lexicales complémentaires.") from error
            self.explorer = module.LexicalExplorer(self._lexicon())
        return self.explorer

    def dispatch(self, operation: str, params: dict):
        if operation == "analyze":
            return analysis.analyze(_string(params, "text"), params.get("options"))
        if operation == "status":
            return {"engine": analysis.engine_status(), "lexicon": self._lexicon().status(),
                    "rewrite": self.rewriter.status()}
        if operation == "lookup":
            return self._lexicon().lookup(_string(params, "word", limit=256))
        if operation == "explore_search":
            return self._explorer().search(_string(params, "query", default="", limit=256),
                                          mode=_string(params, "mode", default="prefix", limit=32),
                                          filters=params.get("filters"), limit=params.get("limit", 60))
        if operation == "lexical_profile":
            entry_id = params.get("entryID")
            if entry_id is not None:
                entry_id = _string(params, "entryID", limit=128)
            return self._explorer().profile(_string(params, "word", limit=256), entry_id=entry_id,
                                           limit=params.get("limit", 40))
        if operation == "lexical_details":
            word = _string(params, "word", limit=256)
            entry_id = params.get("entryID")
            if entry_id is not None:
                entry_id = _string(params, "entryID", limit=256)
            limit = params.get("limit", 60)
            if type(limit) is not int or not 0 <= limit <= 100:
                raise ProtocolError("INVALID_PARAMS", "limit doit être un entier compris entre 0 et 100.")
            lexicon = self._lexicon()
            if isinstance(lexicon, EmptyLexicon):
                return {"word": word, "families": [], "citations": [], "cooccurrences": [],
                        "source": lexicon.message, "license": "CC BY-SA 4.0",
                        "scope": "Aucun corpus local disponible.", "message": lexicon.message}
            try:
                module = importlib.import_module("sillage.lexical_details")
            except ModuleNotFoundError as error:
                raise ProtocolError("LEXICAL_DETAILS_UNAVAILABLE", "Module des usages indisponible ; vérifiez l’installation du moteur local.") from error
            return module.lexical_details(lexicon, word, entry_id=entry_id, limit=limit)
        if operation == "search":
            query = _string(params, "query", limit=256)
            mode = _string(params, "mode", default="prefix")
            if mode not in SEARCH_MODES:
                raise ProtocolError("INVALID_PARAMS", "Mode de recherche lexical inconnu.")
            limit = params.get("limit", 30)
            if type(limit) is not int or not 0 <= limit <= 200:
                raise ProtocolError("INVALID_PARAMS", "limit doit être un entier compris entre 0 et 200.")
            return self._lexicon().search(query, mode=mode, limit=limit)
        if operation == "conjugate":
            verb = _string(params, "verb", limit=150)
            if not verb.strip():
                raise ProtocolError("INVALID_PARAMS", "Indiquez un verbe à l’infinitif.")
            try:
                return analysis.conjugate(verb)
            except analysis.ConjugationError as error:
                if error.code not in {"UNKNOWN_VERB", "ENGINE_UNAVAILABLE"}:
                    raise
                result = self._lexicon().conjugate(verb)
                if result.get("tables"):
                    return result
                raise
        if operation == "guides":
            return self._guides("" if params.get("query") is None else _string(params, "query", limit=256))
        if operation == "syntax":
            text = _string(params, "text")
            try:
                module = importlib.import_module("sillage.syntax")
            except ModuleNotFoundError as error:
                raise ProtocolError("SYNTAX_UNAVAILABLE", "Module syntaxique absent ; préparez les ressources de l’analyse locale.") from error
            profile = _string(params, "profile", default="accurate", limit=32)
            return module.analyze_syntax(text, data_dir=self.data_dir, profile=profile)
        if operation == "review":
            from sillage.semantic_review import review_text
            path = params.get("modelPath")
            if path is not None:
                path = _string(params, "modelPath", limit=4096)
            runtime = params.get("runtimePath")
            if runtime is not None:
                runtime = _string(params, "runtimePath", limit=4096)
            return review_text(self.rewriter, _string(params, "text"), path, runtime_path=runtime)
        if operation == "import_document":
            path = _string(params, "path", limit=4096)
            try:
                module = importlib.import_module("sillage.document_import")
            except ModuleNotFoundError as error:
                raise ProtocolError("DOCUMENT_IMPORT_UNAVAILABLE", "Module DOCX indisponible ; vérifiez l’installation du moteur local.") from error
            try:
                return module.import_document(path)
            except module.DocumentImportError as error:
                raise ProtocolError(error.code, str(error)) from error
        if operation == "export_document":
            path = _string(params, "path", limit=4096)
            text = _string(params, "text")
            formatting = params.get("formatting")
            if formatting is not None and not isinstance(formatting, dict):
                raise ProtocolError("INVALID_PARAMS", "formatting doit être un objet ou null.")
            try:
                module = importlib.import_module("sillage.document_export")
            except ModuleNotFoundError as error:
                raise ProtocolError("DOCUMENT_EXPORT_UNAVAILABLE", "Module d’export DOCX absent ; vérifiez l’installation du moteur local.") from error
            try:
                return module.export_document(path, text, formatting)
            except module.DocumentExportError as error:
                raise ProtocolError(error.code, str(error)) from error
        if operation == "rewrite":
            path = params.get("modelPath")
            if path is not None:
                path = _string(params, "modelPath", limit=4096)
            runtime = params.get("runtimePath")
            if runtime is not None:
                runtime = _string(params, "runtimePath", limit=4096)
            return self.rewriter.rewrite(_string(params, "text"), _string(params, "mode"), path, runtime_path=runtime)
        raise ProtocolError("UNKNOWN_OPERATION", f"Opération inconnue : {operation}")

    def handle(self, request) -> dict:
        request_id = request.get("id") if isinstance(request, dict) and isinstance(request.get("id"), str) else None
        if request_id is not None and any(0xD800 <= ord(c) <= 0xDFFF for c in request_id):
            request_id = None
        try:
            if not isinstance(request, dict):
                raise ProtocolError("INVALID_REQUEST", "La requête doit être un objet JSON.")
            if request_id is None or not request_id or len(request_id) > 256:
                raise ProtocolError("INVALID_REQUEST", "id doit être une chaîne non vide de 256 caractères au maximum.")
            operation = request.get("op")
            if not isinstance(operation, str) or not operation or len(operation) > 128 or any(0xD800 <= ord(c) <= 0xDFFF for c in operation):
                raise ProtocolError("INVALID_REQUEST", "op doit être une chaîne non vide.")
            params = request.get("params", {})
            if not isinstance(params, dict):
                raise ProtocolError("INVALID_PARAMS", "params doit être un objet JSON.")
            with redirect_stdout(sys.stderr):
                result = self.dispatch(operation, params)
            return {"id": request_id, "result": result}
        except (ProtocolError, analysis.ConjugationError, RewriteError) as error:
            return {"id": request_id, "error": {"code": error.code, "message": str(error)}}
        except (ValueError, TypeError) as error:
            return {"id": request_id, "error": {"code": "INVALID_PARAMS", "message": str(error)}}
        except Exception:
            LOGGER.exception("Erreur interne dans l’opération du moteur")
            return {"id": request_id, "error": {"code": "INTERNAL_ERROR", "message": "L’opération a échoué. Consultez les journaux locaux du moteur."}}

    def close(self):
        if self.explorer is not None:
            self.explorer.close()
        if self.lexicon is not None:
            self.lexicon.close()


def _unique_object(pairs):
    result = {}
    for key, value in pairs:
        if key in result:
            raise ValueError(f"Clé JSON répétée : {key}")
        result[key] = value
    return result


def _invalid_constant(value):
    raise ValueError(f"Constante JSON invalide : {value}")


def process_line(server: EngineServer, line: str | bytes) -> dict:
    try:
        if isinstance(line, bytes):
            line = line.decode("utf-8")
        # The transport adds LF after the encoded request. Its framing byte
        # does not consume the JSON payload budget checked by the Swift client.
        line = line.removesuffix("\n")
        if len(line.encode("utf-8")) >= MAX_REQUEST_BYTES:
            raise ProtocolError("REQUEST_TOO_LARGE", "La ligne JSON dépasse la taille maximale autorisée.")
        request = json.loads(line, object_pairs_hook=_unique_object, parse_constant=_invalid_constant)
    except ProtocolError as error:
        return {"id": None, "error": {"code": error.code, "message": str(error)}}
    except (ValueError, UnicodeError, RecursionError) as error:
        return {"id": None, "error": {"code": "INVALID_JSON", "message": f"JSON invalide : {str(error)[:200]}"}}
    return server.handle(request)


def _write_response(response, output):
    try:
        payload = json.dumps(response, ensure_ascii=True, allow_nan=False, separators=(",", ":"))
    except (ValueError, TypeError, RecursionError):
        LOGGER.exception("Réponse du moteur non sérialisable")
        payload = json.dumps({"id": response.get("id"), "error": {
            "code": "INTERNAL_ERROR", "message": "Le moteur a produit un résultat invalide. Consultez ses journaux locaux."}},
            ensure_ascii=True, separators=(",", ":"))
    # ensure_ascii makes character and encoded byte counts identical. Reject
    # the entire result before writing, so a large analysis/lookup cannot tear
    # down the client transport or silently present an incomplete result.
    if len(payload) > MAX_RESPONSE_BYTES:
        payload = json.dumps({"id": response.get("id"), "error": {
            "code": "RESPONSE_TOO_LARGE", "message": "Le résultat dépasse la limite du moteur local. Analysez un extrait plus court ou précisez la recherche."}},
            ensure_ascii=True, separators=(",", ":"))
    output.write(payload + "\n")
    output.flush()


def serve(server: EngineServer, input_stream, output_stream):
    while True:
        line = input_stream.readline(MAX_REQUEST_BYTES + 1)
        if not line:
            return
        if len(line) > MAX_REQUEST_BYTES:
            ending = b"\n" if isinstance(line, bytes) else "\n"
            while line and not line.endswith(ending):
                line = input_stream.readline(MAX_REQUEST_BYTES + 1)
            response = {"id": None, "error": {"code": "REQUEST_TOO_LARGE", "message": "La ligne JSON dépasse la taille maximale autorisée."}}
        else:
            response = process_line(server, line)
        _write_response(response, output_stream)


def main(argv=None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--stdio", action="store_true", help="Lire les requêtes JSONL sur stdin (défaut)")
    mode.add_argument("--request", help="Exécuter une requête JSON puis quitter")
    parser.add_argument("--data-dir", type=Path, default=DEFAULT_DATA_DIR)
    args = parser.parse_args(argv)
    logging.basicConfig(stream=sys.stderr, level=logging.WARNING, format="%(levelname)s %(name)s: %(message)s")
    install_shutdown_handlers()
    try:
        server = EngineServer(args.data_dir)
    except ValueError as error:
        parser.exit(2, f"Configuration du moteur : {error}\n")
    try:
        if args.request is not None:
            _write_response(process_line(server, args.request), sys.stdout)
        else:
            serve(server, sys.stdin.buffer, sys.stdout)
    except (BrokenPipeError, KeyboardInterrupt):
        return 0
    finally:
        server.close()
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
