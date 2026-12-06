"""French writing-assistance engine. Public ranges are UTF-16, never Python indexes.

Only Grammalecte produces spelling/grammar findings. Sillage's independent
rules are advisory and still work when the bundled engine cannot be loaded.
"""
from __future__ import annotations

from collections import defaultdict
from contextlib import contextmanager, redirect_stdout
import hashlib
import importlib
import json
import logging
from pathlib import Path
import re
import sys
import threading
import unicodedata

LOGGER = logging.getLogger(__name__)
from .paths import VENDOR_DIR

VENDOR = VENDOR_DIR
VERSION = "2.3.0"
ARCHIVE_SHA256 = "aaa4219704857778038ecc1db18f6a907994c0125b8e762dcecc69130280684f"
MAX_TEXT_LENGTH = 200_000
_LOCK = threading.RLock()  # Grammalecte stores dictionary/options in module globals.
_ENGINE = None
_MORPHOLOGY_CACHE_WORDS = 8192
_LETTER = r"[^\W\d_]"
WORD_RE = re.compile(rf"{_LETTER}(?:{_LETTER}|[\u0300-\u036f])*(?:[’'\-]{_LETTER}(?:{_LETTER}|[\u0300-\u036f])*)*", re.UNICODE)
TYPOGRAPHY_OPTIONS = frozenset("typo apos esp tab nbsp maj minis num virg poncfin unit nf liga mapos chim".split())
STYLE_OPTIONS = frozenset("bs pleo eleu neg".split())
REPETITION_OPTIONS = frozenset(("redon1", "redon2"))
STOP_WORDS = frozenset("""a ai ainsi alors au aucun aussi autre aux avec avoir bon ça car ce ceci cela ces cet cette chez comme comment dans de des du elle elles en encore est et été être eu eux fait font ici il ils je la le les leur leurs lui ma mais me même mes moi mon ne ni nos notre nous on ont ou où par parce pas peu plus pour pourquoi quand que quel quelle qui sa sans se ses si soi son sont sous sur ta te tes toi ton tous tout toute toutes très tu un une vos votre vous y c d j l m n s t qu aujourd’hui aujourd'hui""".split())


class ConjugationError(ValueError):
    def __init__(self, code: str, message: str):
        super().__init__(message)
        self.code = code


def normalized(word: str) -> str:
    return unicodedata.normalize("NFC", word).replace("'", "’").casefold()


def utf16_offsets(text: str) -> list[int]:
    result = [0]
    for character in text:
        result.append(result[-1] + (2 if ord(character) > 0xFFFF else 1))
    return result


def _normalized_with_offsets(text: str) -> tuple[str, list[int]]:
    """Compose accent sequences for the dictionary while retaining source ranges.

    Each boundary maps to the end of its original combining sequence, so a
    correction cannot leave a detached accent behind in the NSTextView string.
    """
    # Most editor text is already composed and has no combining sequences.
    # Its boundaries are the identity; avoid a normalization call and several
    # temporary objects for every character. Both conditions matter: NFC can
    # still contain uncomposed marks, while Hangul Jamo can compose across two
    # non-mark characters (the existing per-sequence behavior stays unchanged).
    if unicodedata.is_normalized("NFC", text) and not any(
            unicodedata.category(character).startswith("M") for character in text):
        return text, list(range(len(text) + 1))
    parts, boundaries = [], [0]
    start = 0
    while start < len(text):
        end = start + 1
        while end < len(text) and unicodedata.category(text[end]).startswith("M"):
            end += 1
        part = unicodedata.normalize("NFC", text[start:end])
        parts.append(part)
        boundaries.extend([end] * len(part))
        start = end
    return "".join(parts), boundaries


def _validate_text(text: str) -> None:
    if not isinstance(text, str):
        raise ValueError("Le texte doit être une chaîne.")
    if len(text) > MAX_TEXT_LENGTH:
        raise ValueError(f"Le texte dépasse la limite de {MAX_TEXT_LENGTH} caractères.")
    if any(0xD800 <= ord(character) <= 0xDFFF for character in text):
        raise ValueError("Le texte contient un caractère Unicode isolé invalide.")


def validate_options(options: dict | None) -> dict:
    if options is None:
        options = {}
    if not isinstance(options, dict):
        raise ValueError("options doit être un objet.")
    result = {"language": "fr", "reform1990": False, "checkStyle": True,
              "checkTypography": True, "ignoredWords": [], "ignoredRules": []}
    for key in ("reform1990", "checkStyle", "checkTypography"):
        if key in options and type(options[key]) is not bool:
            raise ValueError(f"{key} doit être un booléen.")
    if options.get("language", "fr") != "fr":
        raise ValueError("Seule la langue française (fr) est prise en charge.")
    for key in ("ignoredWords", "ignoredRules"):
        if key in options and (not isinstance(options[key], list) or
                               not all(isinstance(item, str) for item in options[key])):
            raise ValueError(f"{key} doit être une liste de chaînes.")
    result.update({key: options[key] for key in result if key in options})
    return result


@contextmanager
def _bounded_morphology_storage(checker):
    """Retain a bounded upstream cache between requests, under _LOCK.

    Grammalecte's pinned SpellChecker otherwise keeps every encountered word
    in these two dictionaries for the lifetime of the engine. One request is
    already bounded by MAX_TEXT_LENGTH; clear oversized storage on every exit.
    Dictionary switches separately clear storage in _select_dictionary.
    """
    try:
        yield
    finally:
        if max(len(checker._dMorphologies), len(checker._dLemmas)) > _MORPHOLOGY_CACHE_WORDS:
            checker.clearStorage()


class GrammalecteEngine:
    def __init__(self, vendor_dir: Path | str = VENDOR):
        self.vendor_dir = Path(vendor_dir)
        self.checker = None
        self.conj = None
        self._dictionary = None
        self.message = None
        try:
            self._verify()
            with _LOCK, redirect_stdout(sys.stderr):
                path = str(self.vendor_dir.resolve())
                if path not in sys.path:
                    sys.path.insert(0, path)
                module = importlib.import_module("grammalecte.grammar_checker")
                if not Path(module.__file__).resolve().is_relative_to(self.vendor_dir.resolve()):
                    raise ImportError("Une autre installation de Grammalecte masque la version embarquée.")
                self.checker = module.GrammarChecker("fr", "Python")
                if self.checker.gce.version != VERSION or not self.checker.oSpellChecker:
                    raise ImportError("Version Grammalecte incompatible ou dictionnaire absent.")
                self.conj = importlib.import_module("grammalecte.fr.conj")
                self._select_dictionary(False)
                # load() catches some upstream exceptions: verify real grammar execution.
                errors = list(self.checker.gce.parse("Les chat dorment."))
                if not any("chats" in error.get("aSuggestions", []) for error in errors):
                    raise RuntimeError("La vérification fonctionnelle de Grammalecte a échoué.")
        except Exception as error:
            self.checker = None
            self.conj = None
            self.message = f"Grammalecte indisponible : {error}. Exécutez tools/prepare-engine.py."
            LOGGER.warning("%s", self.message)

    def _verify(self) -> None:
        manifest = json.loads((self.vendor_dir / "grammalecte-manifest.json").read_text("utf-8"))
        if manifest.get("version") != VERSION or manifest.get("sha256") != ARCHIVE_SHA256:
            raise ValueError("Manifeste Grammalecte incompatible")
        files = manifest.get("files", {})
        required = {"LICENSE.txt", "grammalecte/fr/gc_engine.py", "grammalecte/fr/conj.py",
                    "grammalecte/graphspell/_dictionaries/fr-classic.json",
                    "grammalecte/graphspell/_dictionaries/fr-reform.json"}
        if not required.issubset(files):
            raise ValueError("Manifeste Grammalecte incomplet")
        for name, digest in files.items():
            path = (self.vendor_dir / name).resolve()
            if not path.is_relative_to(self.vendor_dir.resolve()):
                raise ValueError("Chemin de manifeste invalide")
            if hashlib.sha256(path.read_bytes()).hexdigest() != digest:
                raise ValueError(f"Fichier Grammalecte altéré : {name}")

    def status(self) -> dict:
        result = {"name": "Grammalecte", "version": VERSION, "available": self.checker is not None}
        if self.message:
            result["message"] = self.message
        return result

    def _select_dictionary(self, reform: bool) -> None:
        name = "fr-reform.json" if reform else "fr-classic.json"
        if self._dictionary != name:
            if not self.checker.oSpellChecker.setMainDictionary(name):
                raise RuntimeError(f"Dictionnaire {name} indisponible")
            self.checker.oSpellChecker.clearStorage()
            self._dictionary = name

    def findings(self, text: str, options: dict):
        if not self.checker:
            return [], []
        grammar, spelling = [], []
        with _LOCK, redirect_stdout(sys.stderr), _bounded_morphology_storage(self.checker.oSpellChecker):
            self._select_dictionary(options["reform1990"])
            settings = self.checker.gce.getDefaultOptions()
            settings.update({"html": False, "latex": False, "md": False, "idrule": False,
                             "redon1": False, "redon2": False})
            if not options["checkTypography"]:
                settings.update({name: False for name in TYPOGRAPHY_OPTIONS | {"eepi"}})
            if not options["checkStyle"]:
                settings.update({name: False for name in STYLE_OPTIONS})
            ignored = {normalized(word) for word in options["ignoredWords"]}
            spelling_ignored = bool({"GRAMMALECTE_SPELLING", "Grammalecte:GRAMMALECTE_SPELLING"}
                                    & set(options["ignoredRules"]))
            # Upstream parse() is paragraph-oriented; preserve exact original offsets.
            for match in re.finditer(r"[^\r\n\u2028\u2029]+", text):
                paragraph, positions = _normalized_with_offsets(match.group())
                for error in self.checker.gce.parse(paragraph, "FR", dOptions=settings):
                    start, end = positions[error["nStart"]], positions[error["nEnd"]]
                    if end > start:
                        grammar.append({**error, "nStart": start + match.start(), "nEnd": end + match.start()})
                for error in (() if spelling_ignored else self.checker.oSpellChecker.parseParagraph(paragraph, False)):
                    if normalized(error["sValue"]) in ignored:
                        continue
                    # Suggestions are expensive: compute once per distinct misspelling.
                    start, end = positions[error["nStart"]], positions[error["nEnd"]]
                    if end > start:
                        spelling.append({**error, "nStart": start + match.start(), "nEnd": end + match.start()})
            cache = {}
            for error in spelling:
                word = error["sValue"]
                if word not in cache:
                    values = []
                    if len(word) <= 64:
                        for group in self.checker.oSpellChecker.suggest(word, 8):
                            values.extend(group)
                    cache[word] = list(dict.fromkeys(values))[:8]
                error["aSuggestions"] = cache[word]
        return grammar, spelling


def get_engine() -> GrammalecteEngine:
    global _ENGINE
    with _LOCK:
        if _ENGINE is None:
            _ENGINE = GrammalecteEngine()
        return _ENGINE


def engine_status() -> dict:
    return get_engine().status()


def _sentence_spans(text: str) -> list[tuple[int, int]]:
    spans, start = [], 0
    abbreviations = {"m", "mme", "mmes", "mlle", "mlles", "dr", "pr", "me", "st", "ste", "etc", "cf", "env", "ex", "p", "pp", "av", "apr"}
    for match in re.finditer(r"[.!?…]+[»”\"’')\]]*|(?:\r?\n)[ \t]*(?:\r?\n)", text):
        end = match.end()
        if match.group() == ".":
            before = text[max(0, match.start() - 40):match.start()]
            previous = re.search(r"([^\W\d_]+)$", before)
            if (match.start() and end < len(text) and text[match.start()-1].isdigit() and text[end].isdigit()):
                continue
            if previous and (previous.group().casefold() in abbreviations or
                             (len(previous.group()) == 1 and previous.group().isupper())):
                continue
        if WORD_RE.search(text, start, end):
            spans.append((start, end))
        start = end
    if WORD_RE.search(text, start):
        spans.append((start, len(text)))
    return spans


def _syllables(word: str) -> int:
    # Approximation for the Kandel–Moles readability estimate, not phonetics.
    word = normalized(word)
    return max(1, len(re.findall(r"[aeiouyàâäéèêëîïôöùûüÿœæ]+", word)))


def _statistics(text: str, words: list, spans: list) -> dict:
    count = len(words)
    sentences = len(spans)
    unique = len({normalized(word.group()) for word in words})
    average = count / sentences if sentences else 0.0
    syllables = sum(_syllables(word.group()) for word in words)
    readability = max(0.0, min(100.0, 207 - 1.015 * average - 73.6 * syllables / count)) if count else 0.0
    return {"characters": len(text), "charactersWithoutSpaces": sum(not c.isspace() for c in text),
            "words": count, "sentences": sentences,
            "paragraphs": sum(bool(line.strip()) for line in re.split(r"[\r\n\u2028\u2029]+", text)),
            "readingMinutes": round(count / 200, 3), "averageSentenceLength": round(average, 2),
            "readability": round(readability, 2), "uniqueWords": unique,
            "lexicalDiversity": round(unique / count, 4) if count else 0.0}


def _issue(offsets, rule, category, start, end, message, suggestions=(), *,
           explanation=None, source="Sillage", severity="info", guide=None):
    identity = f"{source}:{rule}:{offsets[start]}:{offsets[end]}"
    value = {"id": hashlib.sha256(identity.encode()).hexdigest()[:24], "ruleID": rule,
             "category": category, "severity": severity, "start": offsets[start],
             "length": offsets[end] - offsets[start], "message": message,
             "explanation": explanation or message, "suggestions": list(suggestions), "source": source}
    if guide:
        value["guideID"] = guide
    return value


def _repetitions(words, offsets, ignored):
    occurrences = defaultdict(list)
    for index, match in enumerate(words):
        word = normalized(match.group())
        if len(word) >= 3 and word not in STOP_WORDS and word not in ignored:
            occurrences[word].append((index, match.start(), match.end()))
    result, issues = [], []
    for word, locations in occurrences.items():
        if len(locations) < 3:
            continue
        result.append({"word": word, "count": len(locations), "ranges": [
            {"start": offsets[start], "length": offsets[end] - offsets[start]} for _, start, end in locations]})
        for previous, current in zip(locations, locations[1:]):
            if current[0] - previous[0] <= 50:
                issues.append(_issue(offsets, "SILLAGE_REPETITION", "repetition", current[1], current[2],
                                     f"« {word} » revient plusieurs fois à proximité.",
                                     explanation="La répétition peut être voulue. Vérifiez sa pertinence sans remplacer systématiquement le mot par un synonyme.",
                                     guide="repetitions"))
    result.sort(key=lambda item: (-item["count"], item["word"]))
    return result, issues


def _style_findings(text, offsets, words, spans):
    issues = []
    for start, end in spans:
        if len(WORD_RE.findall(text[start:end])) > 35:
            while start < end and text[start].isspace():
                start += 1
            issues.append(_issue(offsets, "SILLAGE_LONG_SENTENCE", "style", start, end,
                                 "Phrase longue : envisagez de la scinder.",
                                 explanation="Au-delà de 35 mots, vérifiez les articulations de la phrase. Une phrase longue n’est pas une faute.",
                                 guide="phrases-longues"))
    for pattern, replacement in ((r"\bdans le but de\b", "pour"),
                                  (r"\ben ce qui concerne\b", "concernant"),
                                  (r"\bau jour d[’']aujourd[’']hui\b", "aujourd’hui")):
        for match in re.finditer(pattern, text, re.IGNORECASE):
            suggestion = replacement.capitalize() if match.group()[0].isupper() else replacement
            issues.append(_issue(offsets, "SILLAGE_WORDINESS", "style", match.start(), match.end(),
                                 "Cette tournure peut être allégée.", [suggestion],
                                 explanation="Suggestion de concision facultative ; vérifiez le sens et le rythme dans le contexte.",
                                 guide="pleonasmes" if "au jour" in pattern else "concision"))
    return issues


def _revision_findings(text, offsets, engine, options):
    """Bounded surface patterns, never a semantic diagnosis or a correction.

    Work on NFC but map every boundary back to the unchanged source. Passive
    candidates additionally require bundled dictionary morphology; suffixes do
    not distinguish an adjective, an active compound tense and a passive.
    """
    composed, positions = _normalized_with_offsets(text)
    view = composed.replace("'", "’")  # Same length; case handled by regex flags.
    issues = []

    def add(rule, match, message, explanation, guide):
        issues.append(_issue(offsets, rule, "style", positions[match.start()], positions[match.end()],
                             message, explanation=explanation, guide=guide))

    word = r"[^\W\d_]+"
    gap = r"[ \t\u00a0\u202f]+"
    # Closed phrases: no arbitrary adjective inferred negative from its prefix.
    patterns = (
        ("SILLAGE_DOUBLE_NEGATIVE",
         rf"\b(?:ne{gap}|n’)(?:{word}{gap}){{1,4}}pas{gap}"
         rf"(?:sans\b|(?:impossible|inutile|invraisemblable|inconcevable)\b|ne{gap}(?:pas|jamais)\b)",
         "Négations combinées : vérifiez la portée et la nuance.",
         "Ce repère peut correspondre à une litote voulue. Relisez la phrase entière : nier une impossibilité n’affirme pas une certitude. Aucun remplacement automatique n’est proposé.",
         "negations-combinees"),
        ("SILLAGE_NOMINAL_CIRCUMLOCUTION",
         rf"\b(?:(?:procéder|procède|procèdes|procèdent|procédons|procédez|procédé){gap}à{gap}(?:la|une){gap}(?:vérification|analyse|évaluation)|"
         rf"(?:effectu|réalis)(?:er|e|es|ent|ons|ez|é){gap}(?:la|une){gap}(?:vérification|analyse|évaluation)|"
         rf"(?:assur|effectu)(?:er|e|es|ent|ons|ez|é){gap}la{gap}mise{gap}en{gap}(?:place|œuvre)|"
         rf"(?:faire|fait|fais|faisons|faites|font){gap}l’objet{gap}d’une{gap}(?:analyse|évaluation|vérification))\b",
         "Locution nominale : un verbe plus direct conviendrait-il ?",
         "Cette construction est correcte. Un verbe peut alléger le passage, mais la phase de travail, l’agent et le sens technique doivent être conservés. Le repérage porte sur une liste fermée de locutions et de formes verbales.",
         "locutions-nominales"),
        ("SILLAGE_IMPERSONAL_INTRO",
         rf"\bil{gap}(?:est{gap}à{gap}(?:noter|souligner|rappeler){gap}que|"
         rf"convient{gap}de{gap}(?:noter|souligner|rappeler){gap}que|"
         rf"importe{gap}de{gap}(?:noter|souligner|rappeler){gap}que)\b",
         "Introduction impersonnelle : vérifiez son utilité.",
         "Cette formule peut annoncer une réserve ou guider la lecture. Gardez-la si elle remplit cette fonction ; sa suppression pourrait modifier l’insistance ou le lien avec ce qui précède.",
         "introductions-impersonnelles"),
    )
    for rule, pattern, message, explanation, guide in patterns:
        for match in re.finditer(pattern, view, re.IGNORECASE):
            add(rule, match, message, explanation, guide)

    # An intentionally small action lexicon supports candidates without agent.
    actions = frozenset("envoyer valider approuver publier rédiger signer voter examiner traiter fabriquer construire transmettre annoncer accepter refuser livrer recevoir prendre élire détruire".split())
    # These have common adjectival readings even with a following par phrase.
    states = frozenset("fatiguer épuiser intéresser étonner surprendre inquiéter préoccuper fermer ouvrir occuper isoler".split())
    active = frozenset("aller venir arriver partir entrer sortir monter descendre retourner rentrer passer rester tomber naître mourir devenir revenir parvenir intervenir apparaître disparaître".split())
    passive = re.compile(
        rf"\b(?:(?:a|ont|avait|avaient|aura|auront|aurait|auraient|ait|aient|avoir){gap}été|"
        rf"suis|es|est|sommes|êtes|sont|étais|était|étions|étiez|étaient|serai|seras|sera|serons|serez|seront|"
        rf"serais|serait|serions|seriez|seraient|sois|soit|soyons|soyez|soient|fut|furent|être)"
        rf"{gap}(?:(?:bien|déjà|récemment|finalement|également){gap}){{0,2}}(?P<part>{word})\b",
        re.IGNORECASE)
    agent_pattern = re.compile(rf"{gap}par{gap}(?:{word}|l’|d’)", re.IGNORECASE)
    if engine.checker:
        try:
            with _LOCK, redirect_stdout(sys.stderr), _bounded_morphology_storage(engine.checker.oSpellChecker):
                engine._select_dictionary(options["reform1990"])
                cache = {}
                for match in passive.finditer(view):
                    # Reflexive compound tenses are outside this rule's scope.
                    if re.search(r"(?:\bse\s+|s’|\bme\s+|m’|\bte\s+|t’|\bnous\s+nous\s+|\bvous\s+vous\s+)$",
                                 view[max(0, match.start() - 24):match.start()], re.IGNORECASE):
                        continue
                    part = normalized(match.group("part"))
                    if part not in cache:
                        cache[part] = engine.checker.oSpellChecker.getMorph(part)
                    lemmas = set()
                    for morph in cache[part]:
                        parsed = re.match(r">([^/]+)/:V([^:]+):Q(?=:)", morph)
                        # Grammalecte verb info index 3 marks direct transitivity.
                        if parsed and parsed[2][3:4] == "t":
                            lemmas.add(parsed[1])
                    lemmas -= active | states
                    # Match in place: slicing the entire remaining document for
                    # each candidate copies a quadratic number of characters.
                    agent = agent_pattern.match(view, match.end())
                    if lemmas and (agent or lemmas & actions):
                        add("SILLAGE_PASSIVE_CANDIDATE", match,
                            "Construction passive possible : vérifiez le point de vue choisi.",
                            "La morphologie Grammalecte reconnaît un participe de verbe transitif direct. Le contexte peut encore permettre une lecture d’état. Le passif peut être pertinent pour mettre le résultat au premier plan ; aucune conversion automatique à l’actif n’est proposée.",
                            "passif-et-agent")
        except Exception:
            # A dictionary failure must not suppress grammar or other local rules.
            LOGGER.exception("Repérage du passif indisponible")
    return issues


def _fallback_typography(text, offsets):
    """Small deterministic typography checks, explicitly attributed to Sillage."""
    issues = []
    patterns = [(r"(?<=\w)'(?=\w)", "SILLAGE_APOSTROPHE", "Préférez l’apostrophe typographique.", lambda m: "’"),
                (r"(?<=\S)[ \t]{2,}(?=\S)", "SILLAGE_MULTIPLE_SPACES", "Espaces surnuméraires.", lambda m: " "),
                (r"(?<=\w)(?: +)?[;!?]", "SILLAGE_NBSP", "Une espace insécable précède cette ponctuation.", lambda m: "\u202f" + m.group().strip()),
                (r"(?<=[^\W\d_])(?: +)?:(?!//)", "SILLAGE_NBSP", "Une espace insécable précède le deux-points.", lambda m: "\u00a0:"),
                (r"(?<!\.)\.{3}(?!\.)", "SILLAGE_ELLIPSIS", "Utilisez le caractère points de suspension.", lambda m: "…")]
    for pattern, rule, message, replacement in patterns:
        for match in re.finditer(pattern, text):
            issues.append(_issue(offsets, rule, "typography", match.start(), match.end(), message,
                                 [replacement(match)], severity="warning",
                                 guide="apostrophe-traits-union" if rule == "SILLAGE_APOSTROPHE" else "espaces-insecables"))
    return issues


def analyze(text: str, options: dict | None = None) -> dict:
    _validate_text(text)
    options = validate_options(options)
    offsets = utf16_offsets(text)
    words = list(WORD_RE.finditer(text))
    spans = _sentence_spans(text)
    ignored_words = {normalized(word) for word in options["ignoredWords"]}
    ignored_rules = set(options["ignoredRules"])
    repetitions, repeated_issues = _repetitions(words, offsets, ignored_words)
    engine = get_engine()
    status = engine.status()
    issues = []
    try:
        grammar, spelling = engine.findings(text, options)
    except Exception as error:
        LOGGER.exception("Échec d’analyse Grammalecte")
        grammar, spelling = [], []
        status = {**status, "available": False, "message": f"Échec de l’analyse Grammalecte : {error}"}
    for finding in grammar:
        kind = finding.get("sType", "")
        category = ("typography" if kind in TYPOGRAPHY_OPTIONS else "inclusive" if kind == "eepi"
                    else "style" if kind in STYLE_OPTIONS else "repetition" if kind in REPETITION_OPTIONS else "grammar")
        if category in {"typography", "inclusive"} and not options["checkTypography"]:
            continue
        if category in {"style", "repetition"} and not options["checkStyle"]:
            continue
        guide = {"gn": "accords", "conj": "accord-sujet-verbe", "infi": "infinitif-participe", "imp": "imperatif",
                 "ppas": "participe-passe-etre" if "être" in finding["sRuleId"] else "participe-passe",
                 "esp": "espaces-insecables", "nbsp": "espaces-insecables", "unit": "nombres-unites",
                 "apos": "apostrophe-traits-union", "typo": "espaces-insecables", "eepi": "redaction-inclusive",
                 "pleo": "pleonasmes", "maj": "majuscules-accents", "neg": "negation", "virg": "virgule"}.get(kind)
        issues.append(_issue(offsets, finding["sRuleId"], category, finding["nStart"], finding["nEnd"],
                             finding["sMessage"], finding.get("aSuggestions", []), source="Grammalecte",
                             severity="error" if category == "grammar" else "warning", guide=guide))
    for finding in spelling:
        issues.append(_issue(offsets, "GRAMMALECTE_SPELLING", "spelling", finding["nStart"], finding["nEnd"],
                             f"Mot absent du dictionnaire : « {finding['sValue']} ».", finding.get("aSuggestions", []),
                             explanation="Vérifiez l’orthographe. Un nom propre ou un terme spécialisé peut être ajouté aux mots ignorés.",
                             source="Grammalecte", severity="error"))
    if not status["available"] and options["checkTypography"]:
        issues.extend(_fallback_typography(text, offsets))
    if options["checkStyle"]:
        issues.extend(repeated_issues)
        issues.extend(_style_findings(text, offsets, words, spans))
        issues.extend(_revision_findings(text, offsets, engine, options))
    # Ignore both native rule identifiers and optional qualified identifiers.
    issues = [issue for issue in issues if issue["ruleID"] not in ignored_rules and
              f"{issue['source']}:{issue['ruleID']}" not in ignored_rules]
    issues.sort(key=lambda issue: (issue["start"], issue["length"], issue["ruleID"]))
    return {"issues": issues, "statistics": _statistics(text, words, spans),
            "repetitions": repetitions, "engine": status}


def conjugate(verb: str) -> dict:
    if not isinstance(verb, str) or not verb.strip():
        raise ConjugationError("INVALID_PARAMS", "Indiquez un verbe à l’infinitif.")
    if len(verb) > 150:
        raise ConjugationError("INVALID_PARAMS", "Le verbe est trop long.")
    engine = get_engine()
    if not engine.conj:
        raise ConjugationError("ENGINE_UNAVAILABLE", engine.message or "Grammalecte indisponible.")
    name = normalized(verb.strip())
    pronominal = False
    for prefix in ("s’en ", "s’en", "se ", "s’"):
        if name.startswith(prefix):
            name = name[len(prefix):]
            pronominal = True
            break
    if not engine.conj.isVerb(name):
        raise ConjugationError("UNKNOWN_VERB", f"Le verbe « {verb} » est absent du conjugueur Grammalecte.")
    with _LOCK, redirect_stdout(sys.stderr):
        item = engine.conj.Verb(name)
        if pronominal and item.nPronominable < 0:
            raise ConjugationError("UNKNOWN_VERB", f"« {verb} » n’est pas reconnu comme verbe pronominal.")
        pronominal = pronominal or item.nPronominable == 1
        tables = []

        def add(mood, tense, forms):
            values = [{"pronoun": pronoun, "form": form} for pronoun, form in forms if form and not form.startswith("#")]
            if values:
                tables.append({"mood": mood, "tense": tense, "forms": values})

        persons = ((":1s", "je"), (":2s", "tu"), (":3s", "il"), (":1p", "nous"), (":2p", "vous"), (":3p", "ils"))
        # The pronominal meaning of agir is exclusively impersonal; the
        # upstream paradigm describes the non-pronominal verb as well.
        impersonal_pronominal = pronominal and name == "agir"
        if impersonal_pronominal:
            persons = ((":3s", "il"),)
        finite = [
            ("Indicatif", "Présent", "Passé composé", ":Ip"),
            ("Indicatif", "Imparfait", "Plus-que-parfait", ":Iq"),
            ("Indicatif", "Passé simple", "Passé antérieur", ":Is"),
            ("Indicatif", "Futur simple", "Futur antérieur", ":If"),
            ("Conditionnel", "Présent", "Passé (1re forme)", ":K"),
            ("Subjonctif", "Présent", "Passé", ":Sp"),
            ("Subjonctif", "Imparfait", "Plus-que-parfait", ":Sq")]
        for mood, simple, compound, code in finite:
            for composed, title in ((False, simple), (True, compound)):
                if composed and not item.dConj[":Q"][":m:s"]:
                    continue  # Defective verbs: upstream otherwise returns a bare auxiliary.
                forms = []
                for person, default_pronoun in persons:
                    full = item.conjugue(code, person, pronominal, False, composed, False, False)
                    if not full:
                        continue
                    match = re.match(r"^(j’|je |tu |il |elle |on |nous |vous |ils |elles )", full)
                    pronoun = match.group().strip() if match else default_pronoun
                    form = full[match.end():] if match else full
                    forms.append((pronoun, form))
                add(mood, title, forms)
                if code == ":Sq" and composed:
                    add("Conditionnel", "Passé (2e forme)", forms)
        for composed, title in ((False, "Présent"), (True, "Passé")):
            if composed and not item.dConj[":Q"][":m:s"]:
                continue
            if not impersonal_pronominal:
                add("Impératif", title, [(pronoun, item.imperatif(person, pronominal, False, composed, False))
                                        for person, pronoun in ((":2s", "tu"), (":1p", "nous"), (":2p", "vous"))])
            add("Infinitif", title, [("", item.infinitif(pronominal, False, composed, False, False))])
            add("Participe", "Présent" if not composed else "Composé",
                [("", item.participePresent(pronominal, False, composed, False, False))])
        add("Participe", "Passé", [(label, item.participePasse(code)) for code, label in
                                  ((":m:s", "masculin singulier"), (":f:s", "féminin singulier"),
                                   (":m:p", "masculin pluriel"), (":f:p", "féminin pluriel"))])
    canonical = item.infinitif(pronominal, False, False, False, False)
    return {"verb": canonical, "tables": tables, "source": f"Grammalecte {VERSION} (GPL-3.0)"}
