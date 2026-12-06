#!/usr/bin/env python3
"""Build the supplementary usage index from retained raw records, offline."""
from __future__ import annotations
import argparse
from collections import Counter
import hashlib
import json
import os
from pathlib import Path
import sqlite3
import sys
import time

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "engine"))
from sillage.paths import PREPARED_DATA_DIR
from sillage.lexical_details import (VERSION, MAX_TEXT, MAX_TOKENS, MAX_RECORD,
                                     examples, provenance, raw_record, tokens)

SCHEMA = """
CREATE TABLE metadata(key TEXT PRIMARY KEY,value TEXT NOT NULL) WITHOUT ROWID;
CREATE TABLE sentences(id INTEGER PRIMARY KEY,entry_uid TEXT NOT NULL,entry_word TEXT NOT NULL,text TEXT NOT NULL);
CREATE TABLE postings(token TEXT NOT NULL,sentence_id INTEGER NOT NULL,
 PRIMARY KEY(token,sentence_id)) WITHOUT ROWID;
"""


def build(input_path, output_path, progress_every=100000):
    input_path, output_path = Path(input_path).resolve(), Path(output_path).resolve()
    if input_path == output_path:
        raise ValueError("La sortie doit différer du lexique")
    output_path.parent.mkdir(parents=True, exist_ok=True)
    temporary = output_path.with_name(output_path.name + f".building-{os.getpid()}")
    temporary.unlink(missing_ok=True)
    counts = Counter()
    started = time.monotonic()
    source = sqlite3.connect(input_path.as_uri() + "?mode=ro", uri=True)
    db = sqlite3.connect(temporary)
    try:
        fingerprint, identity = provenance(source, input_path)
        db.execute("PRAGMA journal_mode=OFF")
        db.execute("PRAGMA synchronous=OFF")
        db.execute("PRAGMA cache_size=-32768")
        db.execute("PRAGMA temp_store=FILE")
        db.executescript(SCHEMA)
        for uid, word, payload in source.execute("SELECT uid,word,payload FROM entries ORDER BY id"):
            counts["entries_scanned"] += 1
            raw = raw_record(payload)  # corrupt records abort publication
            retained = 0
            for item in examples(raw):
                terms = tokens(item["text"])
                if len(terms) > MAX_TOKENS:
                    counts["examples_over_token_limit"] += 1
                    continue
                if not terms:
                    counts["examples_without_tokens"] += 1
                    continue
                counts["sentences"] += 1
                retained += 1
                sid = counts["sentences"]
                db.execute("INSERT INTO sentences VALUES(?,?,?,?)", (sid, uid, word, item["text"]))
                db.executemany("INSERT INTO postings VALUES(?,?)", ((t, sid) for t in terms))
                counts["postings"] += len(terms)
                counts["referenced_examples"] += bool(item.get("ref"))
            counts["entries_with_examples"] += bool(retained)
            # Count long examples separately; deduplication is per entry.
            counts["examples_over_text_limit"] += sum(
                1 for obj in [raw, *raw.get("senses", [])] for e in obj.get("examples", [])
                if isinstance(e, dict) and isinstance(e.get("text"), str) and len(e["text"]) > MAX_TEXT)
            if counts["entries_scanned"] % 5000 == 0:
                db.commit()
            if progress_every and counts["entries_scanned"] % progress_every == 0:
                print(f"{counts['entries_scanned']:,} notices ; {counts['sentences']:,} exemples ; {time.monotonic()-started:.0f} s", file=sys.stderr, flush=True)
        if not counts["entries_scanned"]:
            raise ValueError("Corpus vide")
        if provenance(source, input_path)[0] != fingerprint:
            raise ValueError("Le lexique a changé pendant la préparation")
        report = {"version": VERSION, "complete": True, "lexicon_fingerprint": fingerprint,
                  "lexicon_identity": identity, "counts": dict(counts),
                  "limits": {"text_characters": MAX_TEXT, "distinct_tokens_per_example": MAX_TOKENS,
                             "record_bytes": MAX_RECORD, "query_examples": 1000},
                  "method": "Exemples bruts racine/sens ; dédoublonnés par texte dans chaque notice ; doublons entre notices conservés ; tokens Unicode de lettres de 2 à 64 caractères, NFC puis normalize du lexique ; aucune lemmatisation ni statistique éditoriale.",
                  "source": identity["source"], "builder": "Sillage prepare-usage-index.py v1"}
        db.executemany("INSERT INTO metadata VALUES(?,?)", ((k, json.dumps(v, ensure_ascii=False, sort_keys=True)) for k,v in report.items()))
        db.execute("ANALYZE")
        db.commit()
        if db.execute("PRAGMA quick_check").fetchone()[0] != "ok":
            raise ValueError("Index SQLite invalide")
        db.close()
        with temporary.open("rb") as stream:
            os.fsync(stream.fileno())
        digest = hashlib.sha256()
        with temporary.open("rb") as stream:
            for chunk in iter(lambda: stream.read(1024 * 1024), b""):
                digest.update(chunk)
        report.update(database_sha256=digest.hexdigest(), database_bytes=temporary.stat().st_size)
        os.replace(temporary, output_path)
        report_path = output_path.with_name(output_path.stem + "-report.json")
        report_tmp = report_path.with_name(report_path.name + f".part-{os.getpid()}")
        report_tmp.write_text(json.dumps(report, ensure_ascii=False, indent=2, sort_keys=True) + "\n", encoding="utf-8")
        os.replace(report_tmp, report_path)
        print(f"Publié : {counts['sentences']:,} exemples, {counts['postings']:,} postings ; {time.monotonic()-started:.0f} s", file=sys.stderr)
        return report
    finally:
        source.close()
        db.close()
        temporary.unlink(missing_ok=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--input", type=Path, default=PREPARED_DATA_DIR / "lexicon.sqlite3")
    parser.add_argument("--output", type=Path, default=PREPARED_DATA_DIR / "usage.sqlite3")
    args = parser.parse_args()
    build(args.input, args.output)


if __name__ == "__main__":
    main()
