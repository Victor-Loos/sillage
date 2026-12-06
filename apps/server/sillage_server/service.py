"""Transport-independent, stateless French revision service.

Only explicitly selected suggestions or explicitly allowed rules modify text.
All public ranges use UTF-16 code units. No text, request or secret is logged.
"""
from __future__ import annotations

from collections import Counter
from contextlib import contextmanager
import hashlib
import os
from pathlib import Path
import re
from typing import Any

from sillage import analysis, guides
from sillage.lexicon import (Lexicon, SEARCH_MODES, LexicalQueryError,
                             SearchTooBroadError, LexiconUnavailableError)
from sillage.paths import DEFAULT_DATA_DIR

MAX_SELECTIONS = 1000
MAX_OPTION_ITEMS = 1000


class ServiceError(ValueError):
    def __init__(self, code: str, message: str, status_code: int = 400):
        super().__init__(message)
        self.code = code
        self.message = message
        self.status_code = status_code


def _string(value: Any, label: str, limit: int, *, empty: bool = True) -> str:
    if not isinstance(value, str) or len(value) > limit:
        raise ServiceError("INVALID_PARAMS", f"{label} doit être une chaîne de {limit} caractères au maximum.")
    if "\x00" in value or any(0xD800 <= ord(c) <= 0xDFFF for c in value):
        raise ServiceError("INVALID_PARAMS", f"{label} contient un caractère Unicode invalide.")
    if not empty and not value.strip():
        raise ServiceError("INVALID_PARAMS", f"{label} ne doit pas être vide.")
    return value


def _text(value: Any) -> str:
    return _string(value, "text", analysis.MAX_TEXT_LENGTH)


def _options(value: Any) -> dict:
    if value is not None and not isinstance(value, dict):
        raise ServiceError("INVALID_PARAMS", "options doit être un objet.")
    if value:
        unknown = set(value) - {"language", "reform1990", "checkStyle", "checkTypography", "ignoredWords", "ignoredRules"}
        if unknown:
            raise ServiceError("INVALID_PARAMS", "Option de correction inconnue.")
        for name in ("ignoredWords", "ignoredRules"):
            if name in value:
                items = value[name]
                if not isinstance(items, list) or len(items) > MAX_OPTION_ITEMS:
                    raise ServiceError("INVALID_PARAMS", f"{name} doit contenir au plus {MAX_OPTION_ITEMS} éléments.")
                for item in items:
                    _string(item, name, 256, empty=False)
    try:
        result = analysis.validate_options(value)
    except (ValueError, TypeError):
        raise ServiceError("INVALID_PARAMS", "Options invalides : langue fr, booléens et listes de chaînes attendus.") from None
    # Copy mutable options too: the caller cannot alter the snapshot mid-request.
    return {**result, "ignoredWords": list(result["ignoredWords"]), "ignoredRules": list(result["ignoredRules"])}


def _revision(text: str) -> str:
    return hashlib.sha256(text.encode("utf-8")).hexdigest()


def _boundaries(text: str) -> dict[int, int]:
    return {offset: index for index, offset in enumerate(analysis.utf16_offsets(text))}


def _range(issue: dict, boundaries: dict[int, int]) -> tuple[int, int]:
    start, length = issue.get("start"), issue.get("length")
    if type(start) is not int or type(length) is not int or start < 0 or length < 0:
        raise ServiceError("INVALID_ENGINE_RANGE", "Le moteur a produit une plage invalide.", 500)
    end = start + length
    if start not in boundaries or end not in boundaries:
        raise ServiceError("INVALID_ENGINE_RANGE", "Une plage du moteur coupe un caractère Unicode.", 500)
    return boundaries[start], boundaries[end]


def _overlaps(left: dict, right: dict) -> bool:
    a, b = left["start"], right["start"]
    ae, be = a + left["length"], b + right["length"]
    return a < be and b < ae or a == b or (a == ae and b <= a <= be) or (b == be and a <= b <= ae)


class SillageService:
    """No document/session storage; each lexical call owns its SQLite connection.

    A whole analysis holds Grammalecte's global RLock, including the morphology
    used by the passive-voice checks outside its paragraph parser.
    """

    def __init__(self, data_dir: str | Path | None = None):
        self.data_dir = Path(data_dir or os.environ.get("SILLAGE_DATA_DIR") or DEFAULT_DATA_DIR).expanduser().resolve()

    def analyze_text(self, text: str, options: dict | None = None) -> dict:
        text, options = _text(text), _options(options)
        with analysis._LOCK:
            result = analysis.analyze(text, options)
        boundaries = _boundaries(text)
        issues = []
        for issue in result["issues"]:
            start, end = _range(issue, boundaries)
            issues.append({**issue, "original": text[start:end],
                           "contextBefore": text[max(0, start - 60):start],
                           "contextAfter": text[end:end + 60]})
        return {**result, "issues": issues, "revision": _revision(text), "offsetEncoding": "utf-16",
                "summary": {"total": len(issues),
                            "byCategory": dict(Counter(issue["category"] for issue in issues)),
                            "bySeverity": dict(Counter(issue["severity"] for issue in issues))}}

    def apply_corrections(self, text: str, revision: str, corrections: list[dict], options: dict | None = None) -> dict:
        text = _text(text)
        options = _options(options)
        if not isinstance(revision, str) or not re.fullmatch(r"[0-9a-f]{64}", revision):
            raise ServiceError("INVALID_PARAMS", "revision doit être une empreinte SHA-256 hexadécimale.")
        if revision != _revision(text):
            raise ServiceError("STALE_REVISION", "Le texte a changé. Analysez sa version actuelle avant de corriger.", 409)
        if not isinstance(corrections, list) or len(corrections) > MAX_SELECTIONS:
            raise ServiceError("INVALID_PARAMS", f"corrections doit contenir au plus {MAX_SELECTIONS} choix.")
        result = self.analyze_text(text, options)
        issues = {issue["id"]: issue for issue in result["issues"]}
        chosen, identifiers = [], set()
        for item in corrections:
            if not isinstance(item, dict) or set(item) != {"issueID", "replacement"}:
                raise ServiceError("INVALID_PARAMS", "Chaque correction contient seulement issueID et replacement.")
            identifier = _string(item["issueID"], "issueID", 256, empty=False)
            replacement = _string(item["replacement"], "replacement", analysis.MAX_TEXT_LENGTH)
            if identifier in identifiers:
                raise ServiceError("DUPLICATE_CORRECTION", "Une détection a été sélectionnée plusieurs fois.")
            identifiers.add(identifier)
            if identifier not in issues:
                raise ServiceError("UNKNOWN_ISSUE", "Une détection ne correspond pas au texte et aux réglages actuels.", 409)
            issue = issues[identifier]
            if replacement not in issue["suggestions"]:
                raise ServiceError("INVALID_SUGGESTION", "Le remplacement doit être une suggestion proposée pour cette détection.")
            chosen.append({**issue, "replacement": replacement})
        chosen.sort(key=lambda item: (item["start"], item["length"], item["id"]))
        if any(_overlaps(left, right) for left, right in zip(chosen, chosen[1:])):
            raise ServiceError("OVERLAPPING_CORRECTIONS", "Les corrections se chevauchent. Choisissez-en une puis relancez l’analyse.", 409)
        return self._apply(text, chosen, options)

    def _apply(self, text: str, chosen: list[dict], options: dict) -> dict:
        boundaries = _boundaries(text)
        updated = text
        for issue in reversed(chosen):
            start, end = _range(issue, boundaries)
            updated = updated[:start] + issue["replacement"] + updated[end:]
        _text(updated)
        new_analysis = self.analyze_text(updated, options)
        applied = [{"issueID": item["id"], "ruleID": item["ruleID"], "source": item["source"],
                    "start": item["start"], "length": item["length"], "original": item["original"],
                    "replacement": item["replacement"]} for item in chosen]
        return {"text": updated, "revision": new_analysis["revision"], "applied": applied, "analysis": new_analysis}

    def correct_text(self, text: str, options: dict | None = None, rule_ids: list[str] | None = None,
                     max_passes: int = 2) -> dict:
        text, options = _text(text), _options(options)
        if not isinstance(rule_ids, list) or not rule_ids:
            raise ServiceError("RULES_REQUIRED", "Indiquez explicitement les règles autorisées pour la correction automatique.")
        if len(rule_ids) > 256:
            raise ServiceError("INVALID_PARAMS", "Au plus 256 règles peuvent être autorisées.")
        allowed = {_string(rule, "rule_ids", 256, empty=False) for rule in rule_ids}
        if type(max_passes) is not int or not 1 <= max_passes <= 3:
            raise ServiceError("INVALID_PARAMS", "max_passes doit être un entier compris entre 1 et 3.")
        result = self.analyze_text(text, options)
        applied, passes, seen = [], 0, {_revision(text)}
        for pass_index in range(1, max_passes + 1):
            chosen = []
            for issue in sorted(result["issues"], key=lambda item: (item["start"], item["length"], item["id"])):
                if issue["ruleID"] not in allowed and f"{issue['source']}:{issue['ruleID']}" not in allowed:
                    continue
                if len(issue["suggestions"]) != 1 or issue["suggestions"][0] == issue["original"]:
                    continue
                if len(chosen) >= MAX_SELECTIONS:
                    break
                if chosen and _overlaps(chosen[-1], issue):
                    continue
                chosen.append({**issue, "replacement": issue["suggestions"][0]})
            if not chosen:
                break
            update = self._apply(text, chosen, options)
            if update["revision"] in seen:
                break  # Do not oscillate between alternative spellings/rules.
            seen.add(update["revision"])
            before = _revision(text)
            text, result = update["text"], update["analysis"]
            passes += 1
            applied.extend({**item, "pass": pass_index, "sourceRevision": before} for item in update["applied"])
        return {"text": text, "revision": result["revision"], "applied": applied, "analysis": result, "passes": passes}

    @contextmanager
    def _lexicon(self):
        try:
            with Lexicon(self.data_dir) as lexicon:
                yield lexicon
        except ServiceError:
            raise
        except SearchTooBroadError as error:
            raise ServiceError("SEARCH_TOO_BROAD", str(error), 422) from None
        except LexicalQueryError as error:
            raise ServiceError("INVALID_PARAMS", str(error), 400) from None
        except (LexiconUnavailableError, ValueError):
            # A plain ValueError can be corrupt metadata/JSON, never assume it
            # describes the request. Query errors use their explicit subtype.
            raise ServiceError("LEXICON_UNAVAILABLE", "Le corpus lexical est incompatible ou illisible.", 503) from None
        except Exception:
            raise ServiceError("LEXICON_UNAVAILABLE", "Le corpus lexical est indisponible.", 503) from None

    def lookup_word(self, word: str) -> dict:
        word = _string(word, "word", 256, empty=False)
        with self._lexicon() as lexicon:
            return lexicon.lookup(word)

    def conjugate_verb(self, verb: str) -> dict:
        verb = _string(verb, "verb", 150, empty=False)
        try:
            with analysis._LOCK:
                return analysis.conjugate(verb)
        except analysis.ConjugationError as error:
            if error.code not in {"UNKNOWN_VERB", "ENGINE_UNAVAILABLE"}:
                raise ServiceError(error.code, "La conjugaison a échoué.") from None
            with self._lexicon() as lexicon:
                result = lexicon.conjugate(verb)
            if result.get("tables"):
                return result
            raise ServiceError(error.code, "Verbe inconnu ou conjugaison indisponible.", 404) from None

    def search_words(self, query: str, mode: str = "prefix", limit: int = 30) -> dict:
        query = _string(query, "query", 256)
        if not isinstance(mode, str) or mode not in SEARCH_MODES:
            raise ServiceError("INVALID_PARAMS", "Mode de recherche inconnu.")
        if type(limit) is not int or not 0 <= limit <= 200:
            raise ServiceError("INVALID_PARAMS", "limit doit être un entier compris entre 0 et 200.")
        with self._lexicon() as lexicon:
            return lexicon.search(query, mode=mode, limit=limit)

    def get_guides(self, query: str = "") -> dict:
        query = _string(query, "query", 256)
        try:
            return guides.guides(query=query, data_dir=self.data_dir)
        except (ValueError, OSError):
            raise ServiceError("GUIDES_UNAVAILABLE", "Les guides de langue sont indisponibles.", 503) from None

    def status(self) -> dict:
        with analysis._LOCK:
            engine = analysis.engine_status()
        try:
            with self._lexicon() as lexicon:
                state = lexicon.status()
            lexical_state = {"available": state["entries"] > 0, "entries": state["entries"], "source": state["source"]}
        except ServiceError:
            lexical_state = {"available": False, "entries": 0, "source": "Corpus lexical indisponible."}
        return {"engine": engine,
                "lexicon": lexical_state,
                "offsetEncoding": "utf-16", "maxTextLength": analysis.MAX_TEXT_LENGTH,
                "storage": "stateless", "automaticCorrection": "explicit-rule-allowlist"}

    def close(self) -> None:
        """Compatibility with lifespan-managed transports; nothing is held open."""
