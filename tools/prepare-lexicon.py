#!/usr/bin/env python3
"""Reproducible, bounded-memory importer of raw French-edition Wiktextract JSONL.

No pip dependencies. Input may be .jsonl, .jsonl.gz or .jsonl.bz2. Publication is
atomic: a failed download/import never replaces a working lexicon.
"""
from __future__ import annotations

import argparse
import bz2
from collections import Counter
import gzip
import hashlib
import json
import os
from pathlib import Path
import sqlite3
import sys
import time
import urllib.request
import zlib

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "engine"))
from sillage.paths import RESOURCE_DIR, PREPARED_DATA_DIR
from sillage.lexicon import (LICENSE, LICENSE_URL, SCHEMA_VERSION, SOURCE,
                            anagram_key, form_surfaces, lexical_entry, normalize,
                            shortgram_token, source_rhymes)

DEFAULT_LOCK = RESOURCE_DIR / "lexicon-source.json"
DEFAULT_INPUT = PREPARED_DATA_DIR / "lexicon-source" / "frwiktionary-2026-10-01.jsonl.gz"
DEFAULT_OUTPUT = PREPARED_DATA_DIR / "lexicon.sqlite3"


def file_hash(path):
    digest = hashlib.sha256()
    with Path(path).open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def download(url, destination, expected_sha256=None):
    destination = Path(destination)
    destination.parent.mkdir(parents=True, exist_ok=True)
    temporary = destination.with_name(destination.name + ".part")
    request = urllib.request.Request(url, headers={"User-Agent": "Sillage-lexicon-import/1.0 (local open-source dictionary)"})
    digest = hashlib.sha256()
    downloaded = 0
    last_log = 0
    with urllib.request.urlopen(request, timeout=90) as response, temporary.open("wb") as out:
        while True:
            chunk = response.read(1024 * 1024)
            if not chunk:
                break
            out.write(chunk)
            digest.update(chunk)
            downloaded += len(chunk)
            if time.monotonic() - last_log > 10:
                print(f"Téléchargement : {downloaded / 1024**2:.1f} Mio", file=sys.stderr, flush=True)
                last_log = time.monotonic()
    sha = digest.hexdigest()
    if expected_sha256 and sha != expected_sha256:
        raise ValueError(f"SHA-256 différent : attendu {expected_sha256}, reçu {sha}. L’URL Kaikki est mutable ; conserver l’archive épinglée ou revoir explicitement la source.")
    os.replace(temporary, destination)
    return sha


def open_jsonl(path):
    path = Path(path)
    if path.suffix == ".gz":
        return gzip.open(path, "rb")
    if path.suffix == ".bz2":
        return bz2.open(path, "rb")
    return path.open("rb")


_SCHEMA = """
CREATE TABLE metadata(key TEXT PRIMARY KEY, value TEXT NOT NULL) WITHOUT ROWID;
CREATE TABLE sources(id TEXT PRIMARY KEY, metadata TEXT NOT NULL) WITHOUT ROWID;
CREATE TABLE entries(id INTEGER PRIMARY KEY, uid TEXT NOT NULL, word TEXT NOT NULL,
    normal TEXT NOT NULL, pos TEXT NOT NULL, is_form INTEGER NOT NULL,
    source_id TEXT NOT NULL REFERENCES sources(id), payload BLOB NOT NULL);
CREATE TABLE aliases(normal TEXT NOT NULL, entry_id INTEGER NOT NULL REFERENCES entries(id),
    PRIMARY KEY(normal,entry_id)) WITHOUT ROWID;
CREATE TABLE lemma_links(entry_id INTEGER NOT NULL REFERENCES entries(id), lemma TEXT NOT NULL,
    PRIMARY KEY(entry_id,lemma)) WITHOUT ROWID;
CREATE TABLE words(id INTEGER PRIMARY KEY, word TEXT NOT NULL UNIQUE, normal TEXT NOT NULL,
    signature TEXT NOT NULL, priority INTEGER NOT NULL);
CREATE TABLE rhyme_stage(word TEXT NOT NULL,rhyme TEXT NOT NULL);
"""


def import_corpus(input_path, output_path, source=None, expected_sha256=None, progress_every=25000):
    """At most one source record and SQLite's 64 MiB page cache live in memory.

    Temporary sorting/indexing is delegated to SQLite on disk. All raw French
    records are preserved losslessly in a zlib blob, including unmapped fields.
    """
    input_path, output_path = Path(input_path), Path(output_path)
    if input_path.resolve() == output_path.resolve():
        raise ValueError("La sortie ne doit pas remplacer l’archive source")
    with sqlite3.connect(":memory:") as probe:
        try:
            probe.execute("CREATE VIRTUAL TABLE probe USING fts5(value, tokenize='trigram')")
        except sqlite3.OperationalError as exc:
            raise RuntimeError("SQLite avec FTS5 et tokenizer trigram est requis ; utiliser un Python lié à une version SQLite compatible") from exc
    source_sha = file_hash(input_path)
    if expected_sha256 and source_sha != expected_sha256:
        raise ValueError("SHA-256 de l’archive incorrect ; base existante conservée")
    output_path.parent.mkdir(parents=True, exist_ok=True)
    # Each process has its own temporary database. Never share an in-progress DB.
    temporary = output_path.with_name(output_path.name + f".building-{os.getpid()}")
    if temporary.exists():
        temporary.unlink()
    db = sqlite3.connect(temporary)
    started = time.monotonic()
    counts = Counter()
    coverage = Counter()
    parts_of_speech = Counter()
    source = dict(source or {})
    source.update({"id": "frwiktionary-kaikki", "name": SOURCE, "language": "fr",
                   "license": LICENSE, "license_url": LICENSE_URL,
                   "attribution": "Contributeurs du Wiktionnaire francophone ; extraction Kaikki / Wiktextract (Tatu Ylonen et contributeurs)",
                   "sha256": source_sha, "archive_bytes": input_path.stat().st_size,
                   "modifications": "Filtrage lang_code=fr ; projection du protocole ; indexation sans accents, formes et rimes phonétiques ; notices brutes conservées.",
                   "source_url": "https://fr.wiktionary.org/", "history_url": "https://fr.wiktionary.org/w/index.php?title={word}&action=history"})
    word_sql = "INSERT INTO words(word,normal,signature,priority) VALUES(?,?,?,?) ON CONFLICT(word) DO UPDATE SET priority=min(priority,excluded.priority)"

    def add_word(word, priority):
        normal = normalize(word)
        if normal:
            db.execute(word_sql, (word, normal, anagram_key(word), priority))

    try:
        db.execute("PRAGMA page_size=4096")
        db.execute("PRAGMA journal_mode=OFF")  # only the unpublished temporary DB
        db.execute("PRAGMA synchronous=OFF")
        db.execute("PRAGMA cache_size=-65536")
        db.execute("PRAGMA temp_store=FILE")
        db.executescript(_SCHEMA)
        db.execute("INSERT INTO sources VALUES(?,?)", (source["id"], json.dumps(source, ensure_ascii=False, sort_keys=True)))
        with open_jsonl(input_path) as stream:
            for line_number, line in enumerate(stream, 1):
                if not line.strip():
                    continue
                try:
                    raw = json.loads(line)
                except (ValueError, UnicodeDecodeError) as exc:
                    raise ValueError(f"JSONL invalide à la ligne {line_number}") from exc
                if not isinstance(raw, dict):
                    raise ValueError(f"Objet JSON attendu à la ligne {line_number}")
                counts["source_records"] += 1
                if raw.get("lang_code") != "fr":
                    counts["skipped_other_languages"] += 1
                    continue
                if not isinstance(raw.get("word"), str) or not raw["word"].strip():
                    raise ValueError(f"Mot français absent à la ligne {line_number}")
                payload = line.strip()
                uid = "frw-" + hashlib.sha256(payload).hexdigest()[:24]
                entry = lexical_entry(raw, uid)
                senses = raw.get("senses", [])
                is_form = int("form-of" in raw.get("tags", []) or any(s.get("form_of") for s in senses))
                entry_id = counts["entries"] + 1
                db.execute("INSERT INTO entries VALUES(?,?,?,?,?,?,?,?)", (
                    entry_id, uid, raw["word"], normalize(raw["word"]), raw.get("pos", ""),
                    is_form, source["id"], zlib.compress(payload, 6)))
                counts["entries"] += 1
                counts["form_entries"] += is_form
                counts["senses"] += len(senses)
                counts["definitions"] += len(entry["definitions"])
                counts["examples"] += len(entry["examples"])
                counts["synonyms"] += len(entry["synonyms"])
                counts["antonyms"] += len(entry["antonyms"])
                counts["declared_forms"] += len(entry["forms"])
                parts_of_speech[raw.get("pos", "unknown")] += 1
                for field in ("definitions", "examples", "synonyms", "antonyms", "etymology", "pronunciation", "forms", "related"):
                    coverage[field] += bool(entry[field])
                add_word(raw["word"], is_form)
                aliases = set()
                for form in raw.get("forms", []):
                    if not form.get("form"):
                        continue
                    for surface in form_surfaces(form["form"]):
                        add_word(surface, 2)
                        aliases.add(normalize(surface))
                db.executemany("INSERT OR IGNORE INTO aliases VALUES(?,?)", ((a, entry_id) for a in sorted(aliases) if a))
                lemmas = {normalize(link["word"]) for sense in senses for key in ("form_of", "alt_of")
                          for link in sense.get(key, []) if link.get("word")}
                db.executemany("INSERT OR IGNORE INTO lemma_links VALUES(?,?)", ((entry_id, l) for l in sorted(lemmas)))
                rhymes = set(source_rhymes(raw))
                db.executemany("INSERT INTO rhyme_stage VALUES(?,?)", sorted(rhymes))
                if counts["entries"] % 5000 == 0:
                    db.commit()
                if progress_every and counts["entries"] % progress_every == 0:
                    print(f"Import : {counts['entries']:,} entrées françaises ; {line_number:,} notices lues ; {time.monotonic()-started:.0f} s", file=sys.stderr, flush=True)
        if not counts["entries"]:
            raise ValueError("Aucune entrée française : vérifier l’édition du Wiktionnaire et lang_code=fr")
        db.commit()
        print("Création des index B-tree et des rimes…", file=sys.stderr, flush=True)
        db.executescript("""
            CREATE INDEX entries_normal ON entries(normal,is_form,id);
            CREATE INDEX words_normal ON words(normal,word);
            CREATE INDEX words_signature ON words(signature,priority,normal,word);
            CREATE TABLE rhymes(rhyme TEXT NOT NULL,word_id INTEGER NOT NULL REFERENCES words(id),
                PRIMARY KEY(rhyme,word_id)) WITHOUT ROWID;
            INSERT OR IGNORE INTO rhymes SELECT r.rhyme,w.id FROM rhyme_stage r JOIN words w ON w.word=r.word;
            DROP TABLE rhyme_stage;
            CREATE INDEX rhymes_word ON rhymes(word_id,rhyme);
            CREATE VIRTUAL TABLE word_fts USING fts5(normal,content='words',content_rowid='id',tokenize='trigram',detail='full');
            INSERT INTO word_fts(word_fts) VALUES('rebuild');
            CREATE VIRTUAL TABLE short_fts USING fts5(grams,content='',detail='none',columnsize=0);
        """)
        print("Création de l’index FTS des sous-chaînes de 1 et 2 caractères…", file=sys.stderr, flush=True)
        for word_id, normal in db.execute("SELECT id,normal FROM words"):
            grams = set(normal) | {normal[i:i+2] for i in range(len(normal)-1)}
            db.execute("INSERT INTO short_fts(rowid,grams) VALUES(?,?)", (word_id, " ".join(shortgram_token(g) for g in sorted(grams))))
            if word_id % 25000 == 0:
                db.commit()
            if progress_every and word_id % 250000 == 0:
                print(f"Index court : {word_id:,} graphies ; {time.monotonic()-started:.0f} s", file=sys.stderr, flush=True)
        print("Optimisation des index FTS…", file=sys.stderr, flush=True)
        db.execute("INSERT INTO word_fts(word_fts) VALUES('optimize')")
        db.execute("INSERT INTO short_fts(short_fts) VALUES('optimize')")
        print("Calcul de la couverture exacte…", file=sys.stderr, flush=True)
        counts["distinct_headwords"] = db.execute("SELECT count(DISTINCT word) FROM entries").fetchone()[0]
        counts["searchable_words"] = db.execute("SELECT count(*) FROM words").fetchone()[0]
        counts["aliases"] = db.execute("SELECT count(*) FROM aliases").fetchone()[0]
        counts["lemma_links"] = db.execute("SELECT count(*) FROM lemma_links").fetchone()[0]
        counts["rhyme_pairs"] = db.execute("SELECT count(*) FROM rhymes").fetchone()[0]
        counts["words_with_rhymes"] = db.execute("SELECT count(DISTINCT word_id) FROM rhymes").fetchone()[0]
        metadata = {"schema_version": SCHEMA_VERSION, "source": source,
                    "counts": dict(counts), "entries_with": dict(coverage),
                    "parts_of_speech": dict(parts_of_speech),
                    "normalization": "NFKD, casefold, accents retirés, œ→oe, æ→ae, apostrophes/tirets harmonisés",
                    "rhyme_method": "Dernière voyelle prononcée et suite consonantique, schwa final facultatif ; IPA/rimes de la source uniquement",
                    "importer": "Sillage prepare-lexicon.py v1", "complete": True}
        db.executemany("INSERT INTO metadata VALUES(?,?)", ((k, json.dumps(v, ensure_ascii=False, sort_keys=True)) for k, v in metadata.items()))
        db.execute("ANALYZE")
        db.commit()
        # Contentless FTS requires the FTS command as well as SQLite integrity.
        print("Validation de l’intégrité FTS et SQLite…", file=sys.stderr, flush=True)
        db.execute("INSERT INTO word_fts(word_fts,rank) VALUES('integrity-check',1)")
        db.execute("INSERT INTO short_fts(short_fts) VALUES('integrity-check')")
        if db.execute("PRAGMA quick_check").fetchone()[0] != "ok":
            raise ValueError("Échec du contrôle d’intégrité SQLite")
        db.commit()
        db.close()
        # Sync before publishing the complete database atomically.
        with temporary.open("rb") as stream:
            os.fsync(stream.fileno())
        os.replace(temporary, output_path)
        metadata["database_bytes"] = output_path.stat().st_size
        print("Calcul de l’empreinte de la base…", file=sys.stderr, flush=True)
        metadata["database_sha256"] = file_hash(output_path)
        report = output_path.with_name(output_path.stem + "-report.json")
        report_temporary = report.with_suffix(".json.part")
        report_temporary.write_text(json.dumps(metadata, ensure_ascii=False, indent=2, sort_keys=True) + "\n", encoding="utf-8")
        os.replace(report_temporary, report)
        print(f"Base publiée : {output_path} ({metadata['database_bytes'] / 1024**2:.1f} Mio) ; {counts['entries']:,} entrées ; {time.monotonic()-started:.0f} s", file=sys.stderr, flush=True)
        return metadata
    except BaseException:
        db.close()
        temporary.unlink(missing_ok=True)
        raise


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--input", type=Path, default=DEFAULT_INPUT)
    parser.add_argument("--output", type=Path, default=DEFAULT_OUTPUT)
    parser.add_argument("--source-lock", type=Path, default=DEFAULT_LOCK)
    parser.add_argument("--download", action="store_true", help="Télécharger si l’archive locale est absente ; vérifier son SHA-256")
    parser.add_argument("--sha256", help="Empreinte exigée (prioritaire sur le verrou)")
    parser.add_argument("--url", help="URL explicite d’une autre archive brute")
    parser.add_argument("--progress-every", type=int, default=25000)
    args = parser.parse_args()
    lock = json.loads(args.source_lock.read_text(encoding="utf-8")) if args.source_lock.exists() else {}
    # Custom fixtures/datasets do not silently inherit the production hash.
    pinned = ((args.input.resolve() == DEFAULT_INPUT.resolve() and not args.url)
              or args.source_lock.resolve() != DEFAULT_LOCK.resolve())
    expected = args.sha256 or (lock.get("sha256") if pinned else None)
    source = lock if pinned else {"url": args.url} if args.url else {}
    if args.url:
        source = {**source, "url": args.url}
    url = args.url or lock.get("url")
    if args.download and not args.input.exists():
        if not url:
            parser.error("URL absente du verrou ; fournir --url")
        download(url, args.input, expected)
    if not args.input.is_file():
        parser.error("Archive absente ; utiliser --download ou --input")
    import_corpus(args.input, args.output, source=source, expected_sha256=expected, progress_every=args.progress_every)


if __name__ == "__main__":
    main()
