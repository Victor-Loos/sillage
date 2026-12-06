"""Attested lexical relations and example concordances; no network or inference."""
from __future__ import annotations

from collections import Counter
from contextlib import closing
import hashlib
import json
from pathlib import Path
import re
import sqlite3
import unicodedata
from urllib.parse import quote
import zlib

from .lexicon import LICENSE, SOURCE, normalize

VERSION = 1
MAX_RECORD = 4 * 1024 * 1024
MAX_TEXT = 2000
MAX_TOKENS = 128
MAX_SENTENCES = 1000
MAX_ENTRIES = 64
# Function words are excluded from suggestions, but remain searchable anchors.
STOP = frozenset("a au aux avec ce ces cet cette dans de des du elle elles en et eux il ils je la le les leur lui ma mais me mes moi mon ne nos notre nous on ou par pas pour qu que qui sa sans se ses son sur ta te tes toi ton tu un une vos votre vous y d l s c n j m t est sont etre avoir plus comme".split())
TOKEN = re.compile(r"[^\W\d_]+", re.UNICODE)


def tokens(text):
    """Unicode letters, NFC then accent/case folding; apostrophes split tokens."""
    return tuple(dict.fromkeys(normalize(t) for t in TOKEN.findall(unicodedata.normalize("NFC", text))
                               if 2 <= len(t) <= 64))


def raw_record(payload):
    if not isinstance(payload, bytes) or len(payload) > MAX_RECORD:
        raise ValueError("Notice compressée trop volumineuse")
    decoder = zlib.decompressobj()
    data = decoder.decompress(payload, MAX_RECORD + 1)
    if len(data) > MAX_RECORD or not decoder.eof:
        raise ValueError("Notice brute trop volumineuse ou incomplète")
    try:
        raw = json.loads(data)
    except RecursionError as error:
        raise ValueError("Notice brute trop complexe") from error
    if not isinstance(raw, dict):
        raise ValueError("Notice brute invalide")
    senses = raw.get("senses", [])
    if not isinstance(senses, list) or any(not isinstance(sense, dict) for sense in senses):
        raise ValueError("Sens de notice invalides")
    if "word" in raw and (not isinstance(raw["word"], str) or
                          any(0xD800 <= ord(c) <= 0xDFFF for c in raw["word"])):
        raise ValueError("Mot de notice invalide")
    for obj in [raw, *senses]:
        if any(not isinstance(obj.get(key, []), list) for key in ("examples", "derived", "related")):
            raise ValueError("Relations ou exemples de notice invalides")
    return raw


def examples(raw, deduplicate=True):
    seen = set()
    for obj in [raw, *raw.get("senses", [])]:
        for item in obj.get("examples", []):
            text = item.get("text") if isinstance(item, dict) else None
            if isinstance(text, str) and text.strip() and len(text) <= MAX_TEXT and (not deduplicate or text not in seen):
                seen.add(text)
                yield item


def provenance(db, path):
    metadata = {r[0]: json.loads(r[1]) for r in db.execute("SELECT key,substr(value,1,65537) FROM metadata LIMIT 16")}
    if metadata.get("complete") is not True or metadata.get("schema_version") != 1:
        raise ValueError("Lexique incomplet ou version incompatible")
    source = metadata.get("source", {})
    if not isinstance(source, dict) or not isinstance(source.get("sha256"), str) or not re.fullmatch(r"[0-9a-f]{64}", source["sha256"]):
        raise ValueError("Empreinte de l’archive source absente")
    stat = Path(path).stat()
    identity = {"schema_version": metadata["schema_version"], "source": source,
                "counts": metadata.get("counts", {}), "bytes": stat.st_size}
    return hashlib.sha256(json.dumps(identity, sort_keys=True, ensure_ascii=False).encode()).hexdigest(), identity


def _records(lexicon, normal):
    """Only indexed lookups, bounded independently of Lexicon.lookup's result size."""
    db = lexicon._db
    unique = {}
    def collect(cursor):
        for row in cursor:
            unique.setdefault(row[0], None)
            if len(unique) == MAX_ENTRIES:
                break

    # Resolve identifiers first. Direct notices, aliases and lemma links often
    # overlap; copying their compressed blobs on every path wastes I/O/memory.
    collect(db.execute("SELECT id FROM entries WHERE normal=? ORDER BY is_form,id LIMIT ?",
                       (normal, MAX_ENTRIES)))
    if len(unique) < MAX_ENTRIES:
        collect(db.execute("SELECT e.id FROM aliases a JOIN entries e ON e.id=a.entry_id WHERE a.normal=? LIMIT ?",
                           (normal, MAX_ENTRIES)))
    lemmas = set()
    for entry_id in unique:
        lemmas.update(r[0] for r in db.execute("SELECT lemma FROM lemma_links WHERE entry_id=? LIMIT 8", (entry_id,)))
    for lemma in sorted(lemmas)[:8]:
        if len(unique) == MAX_ENTRIES:
            break
        collect(db.execute("SELECT id FROM entries WHERE normal=? ORDER BY is_form,id LIMIT ?",
                           (lemma, MAX_ENTRIES)))
    if not unique:
        return []
    placeholders = ",".join("?" for _ in unique)
    records = {row[0]: row for row in db.execute(
        f"SELECT id,uid,substr(payload,1,{MAX_RECORD + 1}) FROM entries WHERE id IN ({placeholders}) LIMIT ?",
        (*unique, MAX_ENTRIES))}
    return [records[entry_id] for entry_id in unique]


def _cooccurrences(sentences, anchor, limit):
    counts, samples = Counter(), {}
    for text, terms in sentences:
        if anchor not in terms:
            continue
        for term in terms:
            if term == anchor or term in STOP:
                continue
            counts[term] += 1
            sample = samples.setdefault(term, [])
            if len(sample) < 2 and text not in sample:
                sample.append(text)
    return [{"word": term, "count": count, "examples": samples[term]}
            for term, count in sorted(counts.items(), key=lambda x: (-x[1], x[0]))[:limit]]


def lexical_details(lexicon, word: str, entry_id: str | None = None, limit: int = 60) -> dict:
    normal = lexicon._query(word)
    if entry_id is not None and (not isinstance(entry_id, str) or len(entry_id) > 256 or
                                 any(0xD800 <= ord(c) <= 0xDFFF for c in entry_id)):
        raise ValueError("Identifiant d’article invalide")
    if not isinstance(limit, int) or isinstance(limit, bool):
        raise ValueError("La limite doit être un entier")
    limit = max(0, min(limit, 60))
    result = {"word": word, "families": [], "citations": [], "cooccurrences": [],
              "source": SOURCE, "license": LICENSE, "scope": "", "message": None}
    if not normal or lexicon._db is None or not limit:
        result.update(scope="Aucun exemple examiné.", message="Corpus absent, mot vide ou limite nulle.")
        return result
    records = _records(lexicon, normal)
    selected = [row for row in records if entry_id is None or row[1] == entry_id]
    if entry_id is not None and not selected:
        result.update(scope="Aucun article sélectionné.", message="Article introuvable pour ce mot dans la sélection bornée à 64 notices.")
        return result
    local_texts, seen_families, seen_citations = [], set(), set()
    skipped = 0
    for _, uid, payload in selected:
        try:
            raw = raw_record(payload)
        except (ValueError, zlib.error):
            skipped += 1
            continue
        entry_word = raw.get("word", word)
        url = "https://fr.wiktionary.org/wiki/" + quote(entry_word, safe="") + "#fr"
        for obj in [raw, *raw.get("senses", [])]:
            for key, label in (("derived", "Dérivé déclaré"), ("related", "Apparenté déclaré (relation lexicale)")):
                for item in obj.get(key, []):
                    related = item.get("word") if isinstance(item, dict) else None
                    pair = (related, label)
                    if isinstance(related, str) and 0 < len(related) <= 256 and pair not in seen_families:
                        seen_families.add(pair)
                        if len(result["families"]) < limit:
                            result["families"].append({"word": related, "relation": label})
        local_seen = set()
        for item in examples(raw, deduplicate=False):
            text, ref = item["text"], item.get("ref")
            if text not in local_seen and len(local_texts) < MAX_SENTENCES:
                terms = tokens(text)
                if len(terms) <= MAX_TOKENS:
                    local_seen.add(text)
                    local_texts.append((text, terms))
            if isinstance(ref, str) and ref.strip() and len(ref) <= MAX_TEXT:
                key = (text, ref, entry_word)
                if key not in seen_citations and len(result["citations"]) < limit:
                    seen_citations.add(key)
                    result["citations"].append({"text": text, "reference": ref,
                                                "sourceURL": url, "entryWord": entry_word})
    sentences = local_texts
    index = Path(lexicon.path).with_name("usage.sqlite3")
    mode = "Repli sur les seuls exemples des articles sélectionnés"
    message = "Index d’usages absent ; aucune recherche dans le reste du corpus."
    if index.is_file():
        try:
            expected, _ = provenance(lexicon._db, lexicon.path)
            with closing(sqlite3.connect(index.resolve().as_uri() + "?mode=ro", uri=True)) as db:
                db.execute("PRAGMA query_only=ON")
                # A malformed index cannot cause an unbounded scan at runtime.
                budget = iter(range(300))
                db.set_progress_handler(lambda: next(budget, None) is None, 1000)
                meta = {r[0]: json.loads(r[1]) for r in db.execute("SELECT key,substr(value,1,65537) FROM metadata LIMIT 16")}
                if meta.get("version") != VERSION or meta.get("complete") is not True or meta.get("lexicon_fingerprint") != expected:
                    raise ValueError("Version ou provenance différente du lexique courant")
                indexed_texts = [r[0] for r in db.execute(
                    "SELECT substr(s.text,1,?) FROM postings p JOIN sentences s ON s.id=p.sentence_id "
                    "WHERE p.token=? ORDER BY p.sentence_id LIMIT ?", (MAX_TEXT + 1, normal, MAX_SENTENCES))]
                sentences = []
                for text in indexed_texts:
                    if not isinstance(text, str) or len(text) > MAX_TEXT:
                        raise ValueError("Exemple indexé hors limites")
                    terms = tokens(text)
                    if len(terms) > MAX_TOKENS:
                        raise ValueError("Exemple indexé hors limites")
                    # Reuse this validation's tokens for counting below; keep
                    # each example/article, including duplicates between articles.
                    sentences.append((text, terms))
                mode = "Corpus indexé entier, tous articles et homographes confondus"
                message = None
        except (sqlite3.Error, ValueError, TypeError, RecursionError, OSError):
            sentences = local_texts
            message = "Index d’usages incompatible ou illisible ; repli sur les exemples des articles sélectionnés."
    result["cooccurrences"] = _cooccurrences(sentences, normal, limit)
    result["scope"] = (f"{mode} ; {len(sentences)} exemples examinés, au plus {MAX_SENTENCES} premiers "
                       "dans l’ordre du corpus pour l’index, des notices sélectionnées pour le repli. "
                       "Comptes = nombre d’exemples contenant chaque paire de tokens, une fois par exemple/article ; "
                       "doublons entre articles conservés. Tokens de lettres, accents/casse neutralisés, sans lemmatisation ; "
                       "apostrophes et tirets séparateurs, mots-outils exclus des suggestions ; "
                       "128 tokens distincts maximum par exemple de concordance. "
                       "Ce ne sont ni des fréquences générales du français ni des relations syntaxiques. "
                       "Familles et citations : articles sélectionnés, au plus 64 notices ; textes limités à 2 000 caractères.")
    word_tokens = tokens(word)
    if len(word_tokens) != 1 or normal not in word_tokens:
        message = "Cooccurrences disponibles pour un token simple uniquement. " + (message or "")
    if skipped:
        message = (message or "") + f" {skipped} notice(s) illisible(s) ou trop volumineuse(s)."
    result["message"] = message
    return result
