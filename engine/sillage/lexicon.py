"""Local French lexicon. Standard library only; see docs/LEXICON.md.

No network access is performed by this module. Database construction belongs to
tools/prepare-lexicon.py. JSON returned by the public methods follows docs/LEXICON.md.
"""
from __future__ import annotations

import hashlib
import itertools
from functools import lru_cache
import json
import os
from pathlib import Path
import re
import sqlite3
import time
import unicodedata
from urllib.parse import quote
import zlib

SCHEMA_VERSION = 1
_BROAD_MATCHES = 8192
SEARCH_MODES = frozenset({"prefix", "contains", "rhyme", "anagram", "exact", "suffix", "pattern", "anagram_wildcard"})
_SEARCH_SECONDS = 2.0
_SEARCH_STEPS = 1000
SOURCE = "Wiktionnaire français (contributeurs) ; extraction Kaikki / Wiktextract"
LICENSE = "CC BY-SA 4.0"
LICENSE_URL = "https://creativecommons.org/licenses/by-sa/4.0/"
ROOT = Path(__file__).resolve().parents[2]
from .paths import DEFAULT_DATA_DIR
_PUNCT = str.maketrans({"œ": "oe", "æ": "ae", "’": "'", "ʼ": "'",
                       "‐": "-", "‑": "-", "–": "-"})


class LexicalQueryError(ValueError):
    """The requested lexical query is invalid and should be corrected."""


class SearchTooBroadError(LexicalQueryError):
    """A valid query exceeded the bounded search budget; narrow it."""


class LexiconUnavailableError(ValueError):
    """The lexical corpus cannot be opened, read or interpreted safely."""


def normalize(text: str) -> str:
    """Case/diacritic insensitive; preserve spaces and lexical punctuation."""
    text = unicodedata.normalize("NFKD", text.casefold().translate(_PUNCT))
    return " ".join("".join(c for c in text if not unicodedata.combining(c)).split())


def anagram_key(text: str) -> str:
    return "".join(sorted(c for c in normalize(text) if c.isalpha()))


@lru_cache(maxsize=8192)
def shortgram_token(text: str) -> str:
    return "g" + "z".join(format(ord(c), "x") for c in text)


def _unique(values):
    return list(dict.fromkeys(x for x in values if isinstance(x, str) and x.strip()))


def _relations(raw: dict, *names: str) -> list[str]:
    return _unique(item.get("word", "") for obj in [raw, *raw.get("senses", [])]
                   for name in names for item in obj.get(name, []) if isinstance(item, dict))


def lexical_entry(raw: dict, uid: str | None = None) -> dict:
    """Project the rich, retained source record onto the application's protocol."""
    senses = raw.get("senses", [])
    definitions = []
    for sense in senses:
        # Retain usage/domain labels: « familier » is essential semantic data.
        labels = _unique([*sense.get("raw_tags", []), *sense.get("topics", []),
                          *(_TAG_FR.get(t, t) for t in sense.get("tags", [])
                            if t not in {"form-of", "alt-of", "no-gloss"})])
        prefix = "(" + ", ".join(labels) + ") " if labels else ""
        definitions.extend(prefix + g for g in sense.get("glosses", []) if g)
    examples = []
    for obj in [raw, *senses]:
        for example in obj.get("examples", []):
            if isinstance(example, dict) and example.get("text"):
                examples.append(example["text"] + (" (" + example["ref"] + ")" if example.get("ref") else ""))
    genders = _unique(_TAG_FR[t] for t in raw.get("tags", []) if t in {"masculine", "feminine", "neuter"})
    pronunciations = _unique(s.get("ipa", "") for s in raw.get("sounds", []) if isinstance(s, dict))
    forms = []
    seen = set()
    for form in raw.get("forms", []):
        if not form.get("form"):
            continue
        tags = _unique([*form.get("tags", []), *form.get("raw_tags", [])])
        key = (form["form"], tuple(tags))
        if key not in seen:
            forms.append({"form": form["form"], "tags": tags})
            seen.add(key)
    word = raw["word"]
    if uid is None:
        uid = "frw-" + hashlib.sha256(json.dumps(raw, ensure_ascii=False, sort_keys=True,
                                                separators=(",", ":")).encode()).hexdigest()[:24]
    return {
        "id": uid, "word": word, "partOfSpeech": raw.get("pos_title") or _POS_FR.get(raw.get("pos"), raw.get("pos", "")),
        "gender": ", ".join(genders) or None, "pronunciation": " ; ".join(pronunciations) or None,
        "definitions": _unique(definitions), "examples": _unique(examples),
        "synonyms": _relations(raw, "synonyms"), "antonyms": _relations(raw, "antonyms"),
        "etymology": "\n\n".join(raw.get("etymology_texts", [])) or raw.get("etymology_text") or None,
        "related": _relations(raw, "related", "derived", "hypernyms", "hyponyms", "holonyms", "meronyms", "coordinate_terms"),
        "forms": forms, "source": SOURCE,
        "sourceURL": "https://fr.wiktionary.org/wiki/" + quote(word, safe="") + "#fr",
        "license": LICENSE,
    }


_POS_FR = {"noun": "Nom commun", "verb": "Verbe", "adj": "Adjectif", "adv": "Adverbe",
           "name": "Nom propre", "pron": "Pronom", "prep": "Préposition", "conj": "Conjonction"}
_TAG_FR = {"masculine": "masculin", "feminine": "féminin", "neuter": "neutre",
           "plural": "pluriel", "singular": "singulier", "familiar": "familier",
           "colloquial": "familier", "figuratively": "figuré", "archaic": "archaïque",
           "dated": "vieilli", "rare": "rare", "vulgar": "vulgaire", "slang": "argot",
           "pejorative": "péjoratif", "literary": "littéraire", "obsolete": "désuet"}


def clean_ipa(ipa: str) -> str:
    # Keep nasalisation, vowel quality and length; these are phonemic information.
    ipa = unicodedata.normalize("NFD", ipa.strip().strip("\\/[]"))
    return re.sub(r"[.\sˈˌ‿͡]", "", ipa)


def rhyme_key(ipa: str) -> str:
    """Last pronounced vowel nucleus and following consonants (rime pauvre).

    The final schwa is ignored only when another vowel precedes it. This is a
    useful French phonetic search, not an analysis of verse or rime suffisante.
    """
    value = clean_ipa(ipa)
    if any(c in value for c in "[]()/,;"):
        return ""  # optional/alternative transcription, not a reliable segment
    vowels = [i for i, c in enumerate(value) if c in "aeiouyɑɛɔœøəɐɒɜɞɨɪʊʌɯɵ"]
    if not vowels:
        return ""
    if value.endswith("ə") and len(vowels) > 1:
        value = value[:-1]
        vowels.pop()
    return value[vowels[-1]:]


def source_rhymes(raw: dict):
    for sound in raw.get("sounds", []):
        # Prefer the explicit source rhyme, otherwise derive from source IPA.
        key = rhyme_key(sound.get("rhymes") or sound.get("ipa", ""))
        if key:
            yield raw["word"], key
    for form in raw.get("forms", []):
        for ipa in form.get("ipas", []):
            key = rhyme_key(ipa)
            if key:
                yield form["form"], key


_SUBJECT = re.compile(r"^(?:(?:que|qu['’])\s*)?(j['’]|je\s+|tu\s+|il/elle/on\s+|ils/elles\s+|il\s+|elle\s+|on\s+|nous\s+|vous\s+|ils\s+|elles\s+)", re.I)


def form_surfaces(form: str):
    """Index both a source conjugation phrase and its subjectless form."""
    yield form
    bare = _SUBJECT.sub("", form).strip()
    if bare and bare != form:
        yield bare


def database_path(data_dir=None) -> Path:
    path = Path(data_dir or os.environ.get("SILLAGE_DATA_DIR") or DEFAULT_DATA_DIR).expanduser()
    return path if path.suffix in {".sqlite", ".sqlite3", ".db"} else path / "lexicon.sqlite3"


class Lexicon:
    """One read-only connection per server instance (sequential protocol)."""

    def __init__(self, data_dir=None):
        self.path = database_path(data_dir).resolve()
        self._db = None
        self._metadata = {}
        if self.path.is_file():
            try:
                self._db = sqlite3.connect(self.path.as_uri() + "?mode=ro", uri=True)
                self._db.row_factory = sqlite3.Row
                self._db.execute("PRAGMA query_only=ON")
                self._db.execute("PRAGMA cache_size=-16384")
                self._metadata = {r[0]: json.loads(r[1]) for r in self._db.execute("SELECT key,value FROM metadata")}
                if self._metadata.get("schema_version") != SCHEMA_VERSION:
                    raise LexiconUnavailableError("Version du lexique incompatible ; relancer prepare-lexicon.py")
            except (sqlite3.Error, ValueError, TypeError, RecursionError) as error:
                self.close()
                if isinstance(error, LexiconUnavailableError):
                    raise
                raise LexiconUnavailableError("Le lexique ou ses métadonnées sont illisibles ; relancer prepare-lexicon.py") from error

    @property
    def total_entries(self) -> int:
        return self._metadata.get("counts", {}).get("entries", 0)

    def close(self):
        if self._db is not None:
            self._db.close()
            self._db = None

    def __enter__(self):
        return self

    def __exit__(self, *_):
        self.close()

    def status(self) -> dict:
        return {"entries": self.total_entries, "path": str(self.path),
                "source": SOURCE if self._db else "Corpus absent : exécuter tools/prepare-lexicon.py"}

    def metadata(self) -> dict:
        return json.loads(json.dumps(self._metadata))

    @staticmethod
    def _query(value):
        if not isinstance(value, str):
            raise LexicalQueryError("Le mot ou la requête doit être une chaîne")
        if len(value) > 256:
            raise LexicalQueryError("Requête lexicale limitée à 256 caractères")
        if "\x00" in value or any(0xD800 <= ord(c) <= 0xDFFF for c in value):
            raise LexicalQueryError("Caractère Unicode invalide dans la recherche lexicale")
        return normalize(value)

    def lookup(self, word: str) -> dict:
        normal = self._query(word)
        result = {"entries": [], "source": self.status()["source"], "totalEntries": self.total_entries}
        if not normal or self._db is None:
            return result
        direct = list(self._db.execute("SELECT id,word,uid,payload FROM entries WHERE normal=? ORDER BY word<>?,is_form,id", (normal, word.strip())))
        ids = {r["id"] for r in direct}
        rows = list(direct)
        # Declared inflections and subject-stripped conjugation forms.
        for row in self._db.execute("SELECT e.id,e.word,e.uid,e.payload FROM aliases a JOIN entries e ON e.id=a.entry_id WHERE a.normal=? ORDER BY e.is_form,e.id", (normal,)):
            if row["id"] not in ids:
                ids.add(row["id"])
                rows.append(row)
        # Explicit form_of / alt_of links, even if the lemma has no forms table.
        lemmas = set()
        for row in direct:
            lemmas.update(r[0] for r in self._db.execute("SELECT lemma FROM lemma_links WHERE entry_id=?", (row["id"],)))
        for lemma in sorted(lemmas):
            for row in self._db.execute("SELECT id,word,uid,payload FROM entries WHERE normal=? ORDER BY is_form,id", (lemma,)):
                if row["id"] not in ids:
                    ids.add(row["id"])
                    rows.append(row)
        by_uid = {}
        for row in rows:
            if row["uid"] not in by_uid:
                try:
                    by_uid[row["uid"]] = lexical_entry(json.loads(zlib.decompress(row["payload"])), row["uid"])
                except (ValueError, TypeError, KeyError, AttributeError, zlib.error, RecursionError) as error:
                    raise LexiconUnavailableError("Une notice du lexique est illisible ; relancer prepare-lexicon.py") from error
        result["entries"] = list(by_uid.values())
        return result

    def search(self, query: str, mode: str = "prefix", limit: int = 30) -> dict:
        normal = self._query(query)
        if not isinstance(mode, str) or mode not in SEARCH_MODES:
            raise LexicalQueryError("Mode de recherche inconnu : " + str(mode))
        if not isinstance(limit, int) or isinstance(limit, bool):
            raise LexicalQueryError("La limite doit être un entier")
        limit = min(200, max(0, limit))
        signatures = self._wildcard_signatures(normal) if mode == "anagram_wildcard" else None
        result = {"words": [], "totalEntries": self.total_entries}
        if not normal or not limit or self._db is None:
            return result
        if mode in {"exact", "suffix", "pattern", "anagram_wildcard"}:
            result["words"] = self._advanced_words(normal, mode, limit, signatures)
            return result
        deadline = time.monotonic() + _SEARCH_SECONDS
        def rows(sql, arguments):
            return self._bounded_rows(sql, arguments, deadline=deadline)

        if mode == "prefix":
            # Range uses the B-tree, including for single-letter prefixes.
            sql = "SELECT word FROM words WHERE normal>=? AND normal<? ORDER BY normal,word LIMIT ?"
            args = (normal, normal + chr(0x10ffff), limit)
        elif mode == "anagram":
            key = anagram_key(query)
            if not key:
                return result
            sql = "SELECT word FROM words WHERE signature=? AND normal<>? ORDER BY priority,normal,word LIMIT ?"
            args = (key, normal, limit)
        elif mode == "contains":
            if len(normal) >= 3:
                # Quote the entire literal: user input never becomes FTS syntax.
                match = '"' + normal.replace('"', '""') + '"'
                table = "word_fts"
            else:
                # Short n-gram postings use a compact contentless FTS index.
                table, match = "short_fts", shortgram_token(normal)
            broad = rows(f"SELECT rowid FROM {table} WHERE {table} MATCH ? LIMIT 1 OFFSET ?",
                         (match, _BROAD_MATCHES))
            if broad:
                # A common letter can match millions of forms. Sorting every
                # posting and fetching every word is much slower than reading
                # the covering alphabetical index until the result limit.
                sql = "SELECT word FROM words INDEXED BY words_normal WHERE instr(normal,?)>0 ORDER BY normal,word LIMIT ?"
                args = (normal, limit)
            else:
                sql = f"SELECT w.word FROM {table} f JOIN words w ON w.id=f.rowid WHERE {table} MATCH ? AND instr(w.normal,?)>0 ORDER BY w.priority,w.normal,w.word LIMIT ?"
                args = (match, normal, limit)
        else:
            keys = [r[0] for r in rows("SELECT DISTINCT r.rhyme FROM rhymes r JOIN words q ON q.id=r.word_id WHERE q.normal=?", (normal,))]
            if not keys:
                return result
            placeholders = ",".join("?" for _ in keys)
            broad = rows(f"SELECT word_id FROM rhymes WHERE rhyme IN ({placeholders}) LIMIT 1 OFFSET ?",
                         (*keys, _BROAD_MATCHES))
            if broad:
                sql = f"SELECT w.word FROM words w INDEXED BY words_normal WHERE w.normal<>? AND EXISTS (SELECT 1 FROM rhymes r WHERE r.word_id=w.id AND r.rhyme IN ({placeholders})) ORDER BY w.normal,w.word LIMIT ?"
                args = (normal, *keys, limit)
            else:
                sql = f"SELECT DISTINCT w.word,w.priority,w.normal FROM rhymes r JOIN words w ON w.id=r.word_id WHERE r.rhyme IN ({placeholders}) AND w.normal<>? ORDER BY w.priority,w.normal,w.word LIMIT ?"
                args = (*keys, normal, limit)
        result["words"] = [r[0] for r in rows(sql, args)]
        return result

    @staticmethod
    def _wildcard_signatures(normal: str) -> list[str]:
        """One or two ? replace normalized Latin letters; accents use normalize.

        Enumerating at most 351 multisets permits exact indexed lookups rather
        than a scan of millions of inflected forms. As in ordinary anagrams,
        spaces, apostrophes and hyphens do not contribute letters.
        """
        if "*" in normal:
            raise LexicalQueryError("Les anagrammes à jokers acceptent ? ; utilisez le mode Motif pour *.")
        wildcards = normal.count("?")
        if wildcards > 2:
            raise LexicalQueryError("Les anagrammes acceptent au maximum deux jokers ?.")
        letters = anagram_key(normal)
        if len(letters) + wildcards > 48:
            raise LexicalQueryError("Anagramme limitée à 48 lettres après normalisation.")
        if not letters and not wildcards:
            return []
        alphabet = "abcdefghijklmnopqrstuvwxyz"
        return sorted({"".join(sorted(letters + "".join(extra)))
                       for extra in itertools.combinations_with_replacement(alphabet, wildcards)})

    def _bounded_rows(self, sql, arguments, *, deadline=None):
        """Cancel broad pattern scans without returning an incomplete word list."""
        if deadline is None:
            deadline = time.monotonic() + _SEARCH_SECONDS
        # SQLite's busy wait is outside the progress callback and otherwise
        # permits a writer lock to exceed the two-second query budget.
        busy_timeout = self._db.execute("PRAGMA busy_timeout").fetchone()[0]
        self._db.execute("PRAGMA busy_timeout=0")
        self._db.set_progress_handler(lambda: int(time.monotonic() >= deadline), _SEARCH_STEPS)
        try:
            return list(self._db.execute(sql, arguments))
        except sqlite3.Error as error:
            if "interrupt" in str(error).lower() or time.monotonic() >= deadline:
                raise SearchTooBroadError("Recherche trop large : ajoutez des lettres ou précisez le motif.") from error
            raise LexiconUnavailableError("Le lexique est illisible ou verrouillé ; réessayez après la préparation des ressources.") from error
        finally:
            self._db.set_progress_handler(None, 0)
            self._db.execute(f"PRAGMA busy_timeout={busy_timeout}")

    def _advanced_words(self, normal, mode, limit, signatures):
        deadline = time.monotonic() + _SEARCH_SECONDS
        def rows(sql, arguments):
            return self._bounded_rows(sql, arguments, deadline=deadline)

        if mode == "exact":
            sql = "SELECT word FROM words WHERE normal=? ORDER BY priority,word LIMIT ?"
            return [r[0] for r in rows(sql, (normal, limit))]
        if mode == "anagram_wildcard":
            if not signatures:
                return []
            placeholders = ",".join("?" for _ in signatures)
            sql = f"SELECT word FROM words WHERE signature IN ({placeholders}) AND normal<>? ORDER BY priority,normal,word LIMIT ?"
            return [r[0] for r in rows(sql, (*signatures, normal, limit))]

        # Only * and ? are operators in Motif. Brackets are always literal.
        def literal(value):
            return "".join({"[": "[[]", "*": "[*]", "?": "[?]"}.get(c, c) for c in value)
        if mode == "suffix":
            pattern, anchor = "*" + literal(normal), normal
            prefix = ""
        else:
            pattern = normal.replace("[", "[[]")
            pieces = re.split(r"[*?]", normal)
            anchor = max(pieces, key=len)
            prefix = pieces[0]
        if prefix:
            sql = "SELECT word FROM words INDEXED BY words_normal WHERE normal>=? AND normal<? AND normal GLOB ? ORDER BY normal,word LIMIT ?"
            arguments = (prefix, prefix + chr(0x10ffff), pattern, limit)
        elif anchor:
            table = "word_fts" if len(anchor) >= 3 else "short_fts"
            match = '"' + anchor.replace('"', '""') + '"' if len(anchor) >= 3 else shortgram_token(anchor)
            # A very common anchor is faster through the alphabetical index.
            broad = rows(f"SELECT rowid FROM {table} WHERE {table} MATCH ? LIMIT 1 OFFSET ?", (match, _BROAD_MATCHES))
            if broad:
                sql = "SELECT word FROM words INDEXED BY words_normal WHERE normal GLOB ? ORDER BY normal,word LIMIT ?"
                arguments = (pattern, limit)
            else:
                sql = f"SELECT w.word FROM {table} f JOIN words w ON w.id=f.rowid WHERE {table} MATCH ? AND w.normal GLOB ? ORDER BY w.priority,w.normal,w.word LIMIT ?"
                arguments = (match, pattern, limit)
        else:
            sql = "SELECT word FROM words INDEXED BY words_normal WHERE normal GLOB ? ORDER BY normal,word LIMIT ?"
            arguments = (pattern, limit)
        return [r[0] for r in rows(sql, arguments)]

    def conjugate(self, verb: str) -> dict:
        """Source-only fallback; the server should prefer analysis.conjugate."""
        entries = self.lookup(verb)["entries"]
        normal = normalize(verb)
        entries = [e for e in entries if "verbe" in e["partOfSpeech"].casefold()
                   and e["forms"] and normalize(e["word"]) == normal]
        # lookup may resolve an inflection to several unrelated verbs. A
        # conjugation table must belong to one infinitive, not merge those verbs.
        spellings = {e["word"] for e in entries}
        literal = {w for w in spellings if unicodedata.normalize("NFC", w).casefold()
                   == unicodedata.normalize("NFC", verb.strip()).casefold()}
        selected = sorted(literal or spellings)
        if len(selected) > 1:
            return {"verb": verb, "tables": [], "source": "Infinitif ambigu sans accents ; préciser la graphie du verbe"}
        canonical = selected[0] if selected else verb
        tables = {}
        for entry in entries:
            if entry["word"] != canonical:
                continue
            for form in entry["forms"]:
                tags = set(form["tags"])
                mood = next((v for k, v in _MOODS.items() if k in tags), None)
                if not mood:
                    continue
                tense = _tense(tags, form["form"])
                # Source phrase already contains its pronoun. Preserve it once.
                text = form["form"]
                match = _SUBJECT.match(text)
                pronoun = match.group(0).strip() if match else ""
                value = text[match.end():].strip() if match else text
                item = {"pronoun": pronoun, "form": value}
                table = tables.setdefault((mood, tense), [])
                if item not in table:
                    table.append(item)
        return {"verb": canonical, "tables": [{"mood": m, "tense": t, "forms": f} for (m, t), f in tables.items()],
                "source": SOURCE + " (" + LICENSE + ")" if tables else "Aucune conjugaison attestée dans le corpus local"}


_MOODS = {"indicative": "Indicatif", "subjunctive": "Subjonctif", "conditional": "Conditionnel",
          "imperative": "Impératif", "infinitive": "Infinitif", "participle": "Participe", "gerund": "Gérondif"}


def _tense(tags, text):
    if "pluperfect" in tags:
        return "Plus-que-parfait"
    if "anterior" in tags:
        return "Passé antérieur"
    if "future" in tags:
        return "Futur antérieur" if "perfect" in tags else "Futur simple"
    if "imperfect" in tags:
        return "Imparfait"
    if "past" in tags:
        if "indicative" in tags:
            return "Passé composé" if "multiword-construction" in tags else "Passé simple"
        return "Passé"
    return "Présent" if "present" in tags else "Non précisé par la source"


# Simple module functions for servers that do not retain a Lexicon instance.
def lookup(word: str, data_dir=None) -> dict:
    with Lexicon(data_dir) as lexicon:
        return lexicon.lookup(word)


def search(query: str, limit: int = 30, mode: str = "prefix", data_dir=None) -> dict:
    with Lexicon(data_dir) as lexicon:
        return lexicon.search(query, mode=mode, limit=limit)


def status(data_dir=None) -> dict:
    with Lexicon(data_dir) as lexicon:
        return lexicon.status()


def conjugate(verb: str, data_dir=None) -> dict:
    with Lexicon(data_dir) as lexicon:
        return lexicon.conjugate(verb)
