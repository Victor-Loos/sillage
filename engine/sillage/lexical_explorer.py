"""Local, bounded lexical exploration and source-scoped historical evidence.

The supplementary database is prepared offline. Nothing here downloads data or
estimates frequencies. Corpus frequencies never identify a Wiktionnaire sense.
"""
from __future__ import annotations

from collections import Counter
from contextlib import contextmanager
from functools import lru_cache
import json
import itertools
import math
from pathlib import Path
import re
import sqlite3
import time
import unicodedata
from urllib.parse import quote

from .lexicon import LICENSE, SOURCE, anagram_key, normalize
from .lexical_details import MAX_RECORD, provenance, raw_record

VERSION = 1
MAX_QUERY = 128
MAX_RESULTS = 200
MAX_PROFILE = 60
QUERY_SECONDS = 2.0
QUERY_STEPS = 12_000_000
LEXIQUE_URL = "https://openlexicon.fr/datasets-info/Lexique383/README-Lexique.html"
SOURCE_LABEL = "Wiktionnaire francophone / Kaikki ; Lexique 3.83 (New, Pallier et collaborateurs)"
SEARCH_SCOPE = ("Notices françaises du Wiktionnaire ; critères reliés par ET au niveau d’une notice. "
                "Critères Lexique appliqués à une même ligne de même orthographe normalisée et catégorie. "
                "Ces correspondances ne désambiguïsent pas les sens ou les étymologies homographes. "
                "Fréquences par million d’occurrences, corpus de livres et de sous-titres distincts ; "
                "donnée absente exclue des filtres numériques. Aucun téléchargement à l’exécution.")
FREQUENCY_SCOPE = ("Ligne publiée Lexique 3.83 : orthographe et catégorie grammaticale, sans attribution "
                   "à un sens ni à une étymologie du Wiktionnaire. Fréquences par million d’occurrences, non additionnées ; "
                   "0 signifie zéro publié dans ce corpus, une absence reste null. "
                   "Corpus contemporains agrégés, sans série historique.")
MODES = frozenset(("all", "exact", "prefix", "contains", "suffix", "pattern", "anagram",
                   "anagram_wildcard", "rhyme", "definitions", "homophones", "phonetic", "lemma", "nearby"))
POS = {"NOM": "noun", "VER": "verb", "AUX": "verb", "ADJ": "adj", "ADV": "adv",
       "PRO": "pron", "PRE": "prep", "CON": "conj", "ART": "article", "ONO": "onomatopoeia"}
REGISTERS = {"familiar": "familier", "colloquial": "familier", "slang": "argot",
             "vulgar": "vulgaire", "literary": "littéraire", "dated": "vieilli",
             "archaic": "archaïque", "obsolete": "désuet", "rare": "rare",
             "formal": "soutenu", "informal": "familier", "pejorative": "péjoratif",
             "humorous": "humoristique", "ironic": "ironique"}
GENDERS = {"masculine": "m", "feminine": "f", "neuter": "n"}
NUMBERS = {"singular": "s", "plural": "p"}
TEXT_FILTERS = frozenset(("requiredLetters", "excludedLetters", "excludeContains", "definition", "lemma"))
LIST_FILTERS = frozenset(("partsOfSpeech", "excludePartsOfSpeech", "registers", "domains", "genders", "numbers"))
BOOL_FILTERS = frozenset(("headwordsOnly", "multiword", "exactAccents", "hasEtymology", "hasCitation"))
INT_FILTERS = frozenset(("minLength", "maxLength", "minSyllables", "maxSyllables", "maxDistance"))
FLOAT_FILTERS = frozenset(("minBooksFrequency", "maxBooksFrequency", "minSubtitlesFrequency", "maxSubtitlesFrequency"))
FILTERS = TEXT_FILTERS | LIST_FILTERS | BOOL_FILTERS | INT_FILTERS | FLOAT_FILTERS


def exact_text(text):
    return unicodedata.normalize("NFC", text).casefold()


def letters(text):
    return "".join(c for c in normalize(text) if c.isalpha())


@lru_cache(maxsize=32)
def _letter_counts(required):
    # Only short, validated letter criteria; no document or corpus text cache.
    return tuple(Counter(required).items())


def _has_letters(surface, required):
    # Counting in C avoids allocating two Counters per candidate notice. The
    # criterion is constant throughout a query and its tiny cache is bounded.
    counts = _letter_counts(required)
    if len(counts) <= 4:
        return int(all(surface.count(char) >= count for char, count in counts))
    # Keep linear work for long criteria with many distinct letters as well.
    available = Counter(surface)
    return int(all(available[char] >= count for char, count in counts))


def _text(value, name, maximum=MAX_QUERY):
    if not isinstance(value, str) or len(value) > maximum or any(0xD800 <= ord(c) <= 0xDFFF or ord(c) < 32 for c in value):
        raise ValueError(f"{name} : texte valide de {maximum} caractères maximum attendu")
    return value.strip()


def validate_filters(filters):
    if filters is None:
        return {}
    if not isinstance(filters, dict) or set(filters) - FILTERS:
        raise ValueError("Filtres inconnus ou objet filters invalide")
    result = {}
    for key, value in filters.items():
        if value is None:
            continue
        if key in TEXT_FILTERS:
            value = _text(value, key)
            if not value:
                continue
        elif key in LIST_FILTERS:
            if not isinstance(value, list) or len(value) > 16:
                raise ValueError(f"{key} : liste de 16 valeurs maximum attendue")
            value = list(dict.fromkeys(_text(v, key, 64) for v in value))
            if not value or any(not v for v in value):
                continue
        elif key in BOOL_FILTERS:
            if not isinstance(value, bool):
                raise ValueError(f"{key} : booléen attendu")
        else:
            if isinstance(value, bool) or not isinstance(value, (int, float)) or value < 0:
                raise ValueError(f"{key} : nombre positif fini attendu")
            if key in INT_FILTERS and (not isinstance(value, int) or value > (2 if key == "maxDistance" else 128)):
                raise ValueError(f"{key} : entier borné attendu (distance 0…2, autres 0…128)")
            if key in FLOAT_FILTERS and (value > 1_000_000 or not math.isfinite(value)):
                raise ValueError(f"{key} : fréquence par million hors limites")
        result[key] = value
    for lo, hi in (("minLength", "maxLength"), ("minSyllables", "maxSyllables"),
                   ("minBooksFrequency", "maxBooksFrequency"), ("minSubtitlesFrequency", "maxSubtitlesFrequency")):
        if lo in result and hi in result and result[lo] > result[hi]:
            raise ValueError(f"Intervalle inversé : {lo}, {hi}")
    for key in ("requiredLetters", "excludedLetters"):
        if key in result and (not letters(result[key]) or any(not c.isalpha() for c in normalize(result[key]))):
            raise ValueError(f"{key} : lettres uniquement")
    return result


def edit_distance(left, right, bound):
    """Banded Levenshtein, no transposition; returns bound+1 outside the band."""
    if abs(len(left) - len(right)) > bound:
        return bound + 1
    previous = list(range(len(right) + 1))
    for i, char in enumerate(left, 1):
        current = [bound + 1] * (len(right) + 1)
        current[0] = i
        for j in range(max(1, i - bound), min(len(right), i + bound) + 1):
            current[j] = min(previous[j] + 1, current[j - 1] + 1, previous[j - 1] + (char != right[j - 1]))
        if min(current) > bound:
            return bound + 1
        previous = current
    return previous[-1]


def _fts(text):
    # Literal tokens only: the caller cannot inject FTS operators or NEAR trees.
    terms = re.findall(r"[^\W_]+", normalize(text), re.UNICODE)
    if not terms or len(terms) > 12:
        raise ValueError("Définition : 1 à 12 termes littéraux attendus")
    return " AND ".join('"' + t + '"' for t in terms)


def _like(text):
    return text.replace("\\", "\\\\").replace("%", "\\%").replace("_", "\\_")


class LexicalExplorer:
    """Read-only index tied to the exact prepared main lexicon. Close with server."""
    def __init__(self, lexicon, path=None):
        self.lexicon = lexicon
        self.path = Path(path) if path is not None else Path(lexicon.path).with_name("explorer.sqlite3")
        self.db = None
        self.metadata = {}
        self.message = "Index d’exploration absent ; préparer les ressources lexicales complémentaires."
        if not self.path.is_file() or lexicon._db is None:
            return
        db = None
        try:
            db = sqlite3.connect(self.path.resolve().as_uri() + "?mode=ro", uri=True)
            db.row_factory = sqlite3.Row
            db.execute("PRAGMA query_only=ON")
            db.execute("PRAGMA cache_size=-8192")
            db.execute("PRAGMA case_sensitive_like=ON")
            budget = iter(range(500))
            db.set_progress_handler(lambda: next(budget, None) is None, 1000)
            metadata = {r[0]: json.loads(r[1]) for r in db.execute("SELECT key,substr(value,1,65537) FROM metadata LIMIT 16")}
            fingerprint, _ = provenance(lexicon._db, lexicon.path)
            if metadata.get("version") != VERSION or metadata.get("complete") is not True or metadata.get("lexicon_fingerprint") != fingerprint:
                raise ValueError("Provenance ou version différente du lexique courant")
            counts = metadata.get("counts")
            if not isinstance(counts, dict) or type(counts.get("entries")) is not int or counts["entries"] < 0:
                raise ValueError("Comptages de l’index invalides")
            # Fail before accepting an index whose schema is missing core tables.
            for table, columns in (
                ("entries", "id,uid,word,normal,exact,pos,is_form,letters,length,signature,multiword,has_etymology,has_citation"),
                ("lexique", "id,word,normal,exact,lemma,lemma_normal,source_pos,pos,gender,number,phon,syllables,books,subtitles,lemma_books,lemma_subtitles"),
                ("definitions", "rowid"), ("tags", "kind,tag,entry_id"), ("rhymes", "rhyme,entry_id"),
            ):
                db.execute(f"SELECT {columns} FROM {table} LIMIT 0")
            db.set_progress_handler(None, 0)
            db.create_function("has_letters", 2, _has_letters, deterministic=True)
            db.create_function("distance", 3, edit_distance, deterministic=True)
            self.db, self.metadata, self.message = db, metadata, None
        except (OSError, sqlite3.Error, ValueError, TypeError, RecursionError):
            if db is not None:
                db.close()
            self.message = "Index d’exploration incompatible, périmé ou illisible ; reconstruire avec le lexique courant."

    def close(self):
        if self.db is not None:
            self.db.close()
            self.db = None

    @contextmanager
    def _read_budget(self, db):
        started = time.monotonic()
        steps = 0
        def progress():
            nonlocal steps
            steps += 1000
            return steps > QUERY_STEPS or time.monotonic() - started > QUERY_SECONDS
        # A busy handler sleeps outside SQLite's progress callback. Do not let
        # a writer lock bypass the same bound on these read-only requests.
        busy_timeout = db.execute("PRAGMA busy_timeout").fetchone()[0]
        db.execute("PRAGMA busy_timeout=0")
        db.set_progress_handler(progress, 1000)
        try:
            yield
        except sqlite3.Error as error:
            if "interrupt" in str(error).lower():
                raise ValueError("Recherche trop large ; ajouter un préfixe, une catégorie ou des bornes plus étroites. Aucun résultat partiel.") from error
            raise ValueError("Index d’exploration illisible ; reconstruire les ressources.") from error
        finally:
            db.set_progress_handler(None, 0)
            db.execute(f"PRAGMA busy_timeout={busy_timeout}")

    def _query(self, sql, params=()):
        with self._read_budget(self.db):
            return self.db.execute(sql, params).fetchall()

    def search(self, query="", mode="prefix", filters=None, limit=60):
        query = _text(query, "query")
        if not isinstance(mode, str) or mode not in MODES:
            raise ValueError("Mode d’exploration inconnu")
        if isinstance(limit, bool) or not isinstance(limit, int) or not 0 <= limit <= MAX_RESULTS:
            raise ValueError("limit : entier de 0 à 200 attendu")
        filters = validate_filters(filters)
        if "maxDistance" in filters and (mode != "nearby" or not query):
            raise ValueError("maxDistance exige le mode nearby et un mot non vide")
        result = {"words": [], "source": SOURCE_LABEL, "license": LICENSE, "scope": SEARCH_SCOPE,
                  "message": self.message, "available": self.db is not None, "truncated": False,
                  "totalEntries": self.metadata.get("counts", {}).get("entries", 0)}
        if self.db is None or limit == 0:
            return result
        if mode != "all" and not query:
            if not filters:
                return result
            mode = "all"
        effective_filters = {key: value for key, value in filters.items() if key not in {"exactAccents", "headwordsOnly"}}
        if filters.get("headwordsOnly"):
            effective_filters["headwordsOnly"] = True
        if mode == "all" and not effective_filters:
            raise ValueError("Choisir au moins un critère avant de parcourir le corpus")
        normal = normalize(query)
        exact = filters.get("exactAccents", False)
        needle = exact_text(query) if exact else normal
        column = "e.exact" if exact else "e.normal"
        where, params = [], []
        lx, lp = [], []
        needs_lx = False
        if mode == "exact":
            where.append(column + "=?"); params.append(needle)
        elif mode in {"prefix", "contains", "suffix", "pattern"}:
            pattern = _like(needle)
            if mode == "prefix": pattern += "%"
            elif mode == "contains": pattern = "%" + pattern + "%"
            elif mode == "suffix": pattern = "%" + pattern
            else: pattern = pattern.replace("*", "%").replace("?", "_")
            where.append(column + " LIKE ? ESCAPE '\\'"); params.append(pattern)
        elif mode in {"anagram", "anagram_wildcard"}:
            signature = anagram_key(query)
            jokers = query.count("?") if mode == "anagram_wildcard" else 0
            if jokers > 2 or len(signature) + jokers > 64 or not (signature or jokers):
                raise ValueError("Anagramme : 1 à 64 lettres, au plus deux jokers ?")
            if mode == "anagram_wildcard" and any(not c.isalpha() and c not in "? -'" for c in normal):
                raise ValueError("Anagramme à jokers : lettres et ? uniquement")
            if jokers:
                # At most 351 exact signature probes use the existing B-tree.
                # Filtering every word of this length called Python Counter
                # for thousands of notices and could exhaust the query budget.
                signatures = sorted({"".join(sorted(signature + "".join(extra)))
                                     for extra in itertools.combinations_with_replacement("abcdefghijklmnopqrstuvwxyz", jokers)})
                where.extend(("e.signature IN (" + ",".join("?" for _ in signatures) + ")",
                              "e.letters NOT GLOB '*[^a-z]*'"))
                params.extend(signatures)
            else:
                where.append("e.signature=?"); params.append(signature)
            where.append("e.normal<>?"); params.append(normal)
        elif mode == "definitions":
            where.append("e.id IN (SELECT rowid FROM definitions WHERE definitions MATCH ?)"); params.append(_fts(query))
        elif mode == "rhyme":
            where.append("e.id IN (SELECT r.entry_id FROM rhymes r WHERE r.rhyme IN "
                         "(SELECT r2.rhyme FROM rhymes r2 JOIN entries a ON a.id=r2.entry_id WHERE a.normal=?))")
            params.append(normal)
            where.append("e.normal<>?"); params.append(normal)
        elif mode in {"homophones", "phonetic", "lemma"}:
            needs_lx = True
            if mode == "homophones":
                lx.append("x.phon IN (SELECT phon FROM lexique WHERE normal=? AND phon<>'')"); lp.append(normal)
                where.append("e.normal<>?"); params.append(normal)
            elif mode == "phonetic":
                lx.append("x.phon=?"); lp.append(query)  # Lexique phoneme code is case sensitive.
            else:
                lx.append("x.lemma_normal=?"); lp.append(normal)
        elif mode == "nearby":
            if len(normal) > 32 or len(normal) < 2:
                raise ValueError("Proximité : mot de 2 à 32 caractères attendu")
            distance = filters.get("maxDistance", 1)
            # This published vocabulary bounds Python distance calculations to
            # 142,694 source rows rather than millions of inflected headwords.
            where.append("e.normal IN (SELECT normal FROM lexique WHERE length(normal) BETWEEN ? AND ? AND distance(normal,?,?)<=?)")
            params.extend((max(0, len(normal) - distance), len(normal) + distance, normal, distance, distance))
        for key, sql in (("minLength", "e.length>=?"), ("maxLength", "e.length<=?")):
            if key in filters:
                where.append(sql); params.append(filters[key])
        for key, negative in (("partsOfSpeech", False), ("excludePartsOfSpeech", True)):
            if key in filters:
                where.append("e.pos " + ("NOT IN" if negative else "IN") + " (" + ",".join("?" for _ in filters[key]) + ")")
                params.extend(filters[key])
        for key, kind in (("registers", "register"), ("domains", "domain"), ("genders", "gender"), ("numbers", "number")):
            if key in filters:
                where.append("e.id IN (SELECT entry_id FROM tags WHERE kind=? AND tag IN (" + ",".join("?" for _ in filters[key]) + "))")
                params.extend((kind, *(normalize(v) for v in filters[key])))
        for key, col in (("hasEtymology", "e.has_etymology"), ("hasCitation", "e.has_citation"), ("multiword", "e.multiword")):
            if key in filters:
                where.append(col + "=?"); params.append(int(filters[key]))
        if filters.get("headwordsOnly"):
            where.append("e.is_form=0")
        if "requiredLetters" in filters:
            where.append("has_letters(e.letters,?)=1"); params.append(letters(filters["requiredLetters"]))
        if "excludedLetters" in filters:
            where.extend("instr(e.letters,?)=0" for _ in set(letters(filters["excludedLetters"])))
            params.extend(sorted(set(letters(filters["excludedLetters"]))))
        if "excludeContains" in filters:
            where.append("instr(e.normal,?)=0"); params.append(normalize(filters["excludeContains"]))
        if "definition" in filters:
            where.append("e.id IN (SELECT rowid FROM definitions WHERE definitions MATCH ?)"); params.append(_fts(filters["definition"]))
        for key, col, op in (("minSyllables", "syllables", ">="), ("maxSyllables", "syllables", "<="),
                             ("minBooksFrequency", "books", ">="), ("maxBooksFrequency", "books", "<="),
                             ("minSubtitlesFrequency", "subtitles", ">="), ("maxSubtitlesFrequency", "subtitles", "<=")):
            if key in filters:
                needs_lx = True; lx.append("x." + col + op + "?"); lp.append(filters[key])
        if "lemma" in filters:
            needs_lx = True; lx.append("x.lemma_normal=?"); lp.append(normalize(filters["lemma"]))
        if needs_lx:
            where.append("e.id IN (SELECT candidate.id FROM lexique x JOIN entries candidate "
                         "ON candidate.normal=x.normal AND candidate.pos=x.pos WHERE " + " AND ".join(lx) + ")")
            params.extend(lp)
        # A single statement, no truncated candidate stage: filters precede LIMIT.
        rows = self._query("SELECT DISTINCT e.word,e.normal FROM entries e WHERE " + " AND ".join(where or ["1"])
                           + " ORDER BY e.normal,e.word LIMIT ?", (*params, limit + 1))
        result["words"] = [r[0] for r in rows[:limit]]
        result["truncated"] = len(rows) > limit
        if mode == "nearby":
            result["scope"] += " Proximité orthographique limitée au vocabulaire publié de Lexique 3.83 ; accents neutralisés, sans transposition."
        if exact and mode not in {"exact", "prefix", "contains", "suffix", "pattern"}:
            result["message"] = "L’option accents exacts concerne les modes orthographiques ; les autres modes gardent leur sémantique propre."
        return result

    def profile(self, word, entry_id=None, limit=40):
        word = _text(word, "word", 256)
        if entry_id is not None:
            entry_id = _text(entry_id, "entryID", 128)
        if isinstance(limit, bool) or not isinstance(limit, int) or not 0 <= limit <= MAX_PROFILE:
            raise ValueError("limit : entier de 0 à 60 attendu")
        result = {"word": word, "selectedEntryID": None, "choices": [], "history": [], "meanings": [],
                  "frequencies": [], "source": SOURCE_LABEL, "license": LICENSE, "message": self.message,
                  "scope": (f"Au plus {limit} preuves, {limit} sens et {limit} lignes Lexique ; sélection parmi au plus 64 notices par liens de flexion déclarés. "
                            "Histoire limitée à la notice explicitement sélectionnée ; les dates sont des mentions dans les sources, jamais des premières attestations établies. " + FREQUENCY_SCOPE)}
        if self.lexicon._db is None or not word:
            return result
        # Existing indexed resolver includes only source-declared inflections.
        from .lexical_details import _records
        with self._read_budget(self.lexicon._db):
            rows = _records(self.lexicon, normalize(word))
        selected = None
        for _, uid, payload in rows:
            raw = raw_record(payload)
            # Keep only the selected raw notice, rather than up to 64 expanded
            # JSON payloads (each may be four MiB) for a single profile.
            if uid == entry_id or (entry_id is None and len(rows) == 1):
                selected = (uid, raw)
            result["choices"].append({"entryID": uid, "word": raw.get("word", word), "partOfSpeech": raw.get("pos", "")})
        if entry_id is not None and selected is None:
            result["message"] = "Notice introuvable pour ce mot dans la sélection bornée à 64 notices."
            return result
        if selected is None and len(rows) > 1:
            result["message"] = "Plusieurs notices : choisir un homographe pour consulter son histoire. " + (self.message or "")
        selected_word, selected_pos = word, None
        if selected:
            uid, raw = selected
            selected_word, selected_pos = raw.get("word", word), raw.get("pos", "")
            result["selectedEntryID"] = uid
            result["history"], result["meanings"] = history_evidence(raw, limit)
        if self.db is not None and limit:
            params = [exact_text(selected_word)]
            sql = "SELECT * FROM lexique WHERE exact=?"
            if selected is not None:
                sql += " AND pos=?"; params.append(selected_pos)
            sql += " ORDER BY id LIMIT ?"; params.append(limit)
            for row in self._query(sql, params):
                result["frequencies"].append({"word": row["word"], "lemma": row["lemma"], "partOfSpeech": row["source_pos"],
                    "gender": row["gender"], "number": row["number"], "phonetic": row["phon"], "syllables": row["syllables"],
                    "booksPerMillion": row["books"], "subtitlesPerMillion": row["subtitles"],
                    "lemmaBooksPerMillion": row["lemma_books"], "lemmaSubtitlesPerMillion": row["lemma_subtitles"],
                    "sourceURL": LEXIQUE_URL, "license": LICENSE, "scope": FREQUENCY_SCOPE})
        return result


def source_tags(raw):
    """Only declared source tags. Missing register does not imply neutral."""
    pairs = set()
    for obj in [raw, *raw.get("senses", [])]:
        for tag in obj.get("tags", []):
            if tag in REGISTERS: pairs.add(("register", normalize(REGISTERS[tag])))
            if tag in GENDERS: pairs.add(("gender", GENDERS[tag]))
            if tag in NUMBERS: pairs.add(("number", NUMBERS[tag]))
        for tag in obj.get("raw_tags", []):
            normal = normalize(tag)
            if normal in {normalize(v) for v in REGISTERS.values()}:
                pairs.add(("register", normal))
        for domain in obj.get("topics", []):
            if isinstance(domain, str) and len(domain) <= 128:
                pairs.add(("domain", normalize(domain)))
    return sorted(pairs)


_YEAR = re.compile(r"\b(?:1[0-9]{3}|20[0-2][0-9])\b")
_CENTURY = re.compile(r"\b([IVX]{1,6})(?:e|er|ème|ᵉ|\^\((?:e|er|ème)\))?\s+siècle\b", re.I)
_BCE = re.compile(r"\s*(?:avant|av\.?)\s*(?:J[ée]sus(?:-Christ)?|J\.?\s*[-–]?\s*C\.?|notre [èe]re)", re.I)


def _date_era(text, match, start, end):
    """Do not accidentally turn an explicit BCE mention into a CE date."""
    suffix = _BCE.match(text[match.end():match.end() + 48])
    if suffix:
        return match.group() + suffix.group(), None, None
    return match.group(), start, end


def mentioned_dates(text, role):
    """Transcribe date mentions; chronology/first use is deliberately not inferred."""
    dates, seen = [], set()
    def add(label, start, end, precision):
        if (label, role) not in seen:
            seen.add((label, role))
            dates.append({"label": label, "startYear": start, "endYear": end,
                          "precision": precision, "uncertain": True, "role": role})
    for match in _YEAR.finditer(text):
        if re.search(r"(?:pages?|pp?|n[°o]|tome|volume|vol)\.?\s*(?:\d+\s*[-–—,]\s*)*$",
                     text[max(0, match.start()-80):match.start()], re.I):
            continue
        label, start, end = _date_era(text, match, int(match.group()), int(match.group()))
        add(label, start, end, "yearMention")
        if len(dates) == 12:
            return dates
    for match in _CENTURY.finditer(text):
        roman, number, previous = match.group(1).upper(), 0, 0
        for char in reversed(roman):
            value = {"I": 1, "V": 5, "X": 10}[char]
            number += -value if value < previous else value
            previous = max(previous, value)
        canonical = ("I II III IV V VI VII VIII IX X XI XII XIII XIV XV XVI XVII XVIII XIX XX XXI").split()
        if 1 <= number <= 21 and canonical[number - 1] == roman:
            label, start, end = _date_era(text, match, (number - 1) * 100 + 1, number * 100)
            add(label, start, end, "centuryMention")
            if len(dates) == 12:
                break
    return dates


def history_evidence(raw, limit=40):
    if not limit:
        return [], []
    url = "https://fr.wiktionary.org/wiki/" + quote(raw.get("word", ""), safe="") + "#fr"
    history, meanings = [], []
    etymologies = raw.get("etymology_texts", []) or ([raw["etymology_text"]] if raw.get("etymology_text") else [])
    for text in etymologies[:limit]:
        if isinstance(text, str) and text.strip():
            text = text[:12000]
            history.append({"kind": "etymology", "text": text, "reference": "Étymologie transmise par le Wiktionnaire",
                            "sourceURL": url, "originalURL": None, "dates": mentioned_dates(text, "etymologyContext"), "senseIndex": None})
    seen = set()
    for index, sense in enumerate(raw.get("senses", [])[:limit]):
        if len(meanings) < limit:
            meanings.append({"senseIndex": index, "definitions": [t[:4000] for t in sense.get("glosses", []) if isinstance(t, str)][:16],
                             "registers": sorted({REGISTERS[t] for t in sense.get("tags", []) if t in REGISTERS}),
                             "labels": [t[:128] for t in [*sense.get("raw_tags", []), *sense.get("topics", [])] if isinstance(t, str)][:32]})
    for index, obj in [(None, raw), *enumerate(raw.get("senses", []))]:
        if len(history) >= limit:
            break
        for example in obj.get("examples", []):
            if not isinstance(example, dict):
                continue
            text, ref = example.get("text"), example.get("ref")
            if not isinstance(text, str) or not isinstance(ref, str) or not ref.strip() or (text, ref) in seen:
                continue
            seen.add((text, ref))
            if len(history) >= limit:
                break
            text, ref = text[:4000], ref[:4000]
            history.append({"kind": "citation", "text": text, "reference": ref, "sourceURL": url,
                            "originalURL": original_reference_url(example),
                            "dates": mentioned_dates(ref, "citationReference"), "senseIndex": index})
    return history[:limit], meanings


def original_reference_url(example):
    """Keep an explicit source URL; never guess one from an author/title/site name."""
    for key in ("ref_url", "url"):
        value = example.get(key)
        if isinstance(value, str) and len(value) <= 2048 and re.fullmatch(r"https?://[^\s<>]+", value):
            return value
    match = re.search(r"https?://[^\s<>\"\[\]]+", example.get("ref", ""))
    return match.group().rstrip(".,;") if match and len(match.group()) <= 2048 else None


def explore_search(explorer, query="", mode="prefix", filters=None, limit=60):
    return explorer.search(query, mode, filters, limit)


def lexical_profile(explorer, word, entry_id=None, limit=40):
    return explorer.profile(word, entry_id, limit)
