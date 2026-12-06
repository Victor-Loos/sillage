#!/usr/bin/env python3
"""Atomic, streaming supplementary index: pinned Lexique383 + retained Wiktextract.

No dependencies, no runtime downloads. The main lexicon is opened read-only;
its lossless compressed original notices are streamed one at a time.
"""
from __future__ import annotations

import argparse
from collections import Counter
import csv
import hashlib
import json
import math
import os
from pathlib import Path
import sqlite3
import sys
import time
import urllib.request

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "engine"))
from sillage.paths import RESOURCE_DIR, PREPARED_DATA_DIR, CACHE_DIR
from sillage.lexicon import anagram_key, normalize, source_rhymes
from sillage.lexical_details import provenance, raw_record
from sillage.lexical_explorer import VERSION, POS, exact_text, history_evidence, letters, source_tags

MANIFEST = RESOURCE_DIR / "explorer-manifest.json"
SCHEMA = """
CREATE TABLE metadata(key TEXT PRIMARY KEY,value TEXT NOT NULL) WITHOUT ROWID;
CREATE TABLE entries(id INTEGER PRIMARY KEY,uid TEXT UNIQUE NOT NULL,word TEXT NOT NULL,
 normal TEXT NOT NULL,exact TEXT NOT NULL,pos TEXT NOT NULL,is_form INTEGER NOT NULL,
 letters TEXT NOT NULL,length INTEGER NOT NULL,normal_length INTEGER NOT NULL,signature TEXT NOT NULL,
 multiword INTEGER NOT NULL,has_etymology INTEGER NOT NULL,has_citation INTEGER NOT NULL);
CREATE TABLE tags(kind TEXT NOT NULL,tag TEXT NOT NULL,entry_id INTEGER NOT NULL,
 PRIMARY KEY(kind,tag,entry_id)) WITHOUT ROWID;
CREATE TABLE rhymes(rhyme TEXT NOT NULL,entry_id INTEGER NOT NULL,PRIMARY KEY(rhyme,entry_id)) WITHOUT ROWID;
CREATE VIRTUAL TABLE definitions USING fts5(text,content='',tokenize='unicode61 remove_diacritics 2');
CREATE TABLE lexique(id INTEGER PRIMARY KEY,word TEXT NOT NULL,normal TEXT NOT NULL,exact TEXT NOT NULL,
 lemma TEXT NOT NULL,lemma_normal TEXT NOT NULL,source_pos TEXT NOT NULL,pos TEXT NOT NULL,
 gender TEXT,number TEXT,phon TEXT NOT NULL,syllables INTEGER,books REAL,subtitles REAL,
 lemma_books REAL,lemma_subtitles REAL);
"""


def file_hash(path):
    digest = hashlib.sha256()
    with Path(path).open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def download(source, destination):
    destination = Path(destination)
    if destination.exists():
        if file_hash(destination) != source["sha256"]:
            raise ValueError("Source Lexique locale différente du manifeste ; fichier conservé")
        return
    destination.parent.mkdir(parents=True, exist_ok=True)
    temporary = destination.with_name(destination.name + f".part-{os.getpid()}")
    try:
        request = urllib.request.Request(source["url"], headers={"User-Agent": "Sillage-Explorer/1.0"})
        with urllib.request.urlopen(request, timeout=90) as response, temporary.open("wb") as out:
            total = 0
            while chunk := response.read(1024 * 1024):
                total += len(chunk)
                if total > 64 * 1024 * 1024:
                    raise ValueError("Source Lexique hors limite de téléchargement (64 Mio)")
                out.write(chunk)
        if file_hash(temporary) != source["sha256"]:
            raise ValueError("SHA-256 Lexique différent du manifeste ; aucune publication")
        os.replace(temporary, destination)
    finally:
        temporary.unlink(missing_ok=True)


def number(value, integer=False):
    if not value:
        return None
    result = float(value)
    if not math.isfinite(result) or result < 0 or (integer and not result.is_integer()):
        raise ValueError("Nombre Lexique invalide")
    return int(result) if integer else result


def build(lexicon_path, lexique_path, output, manifest=None, progress_every=100000):
    manifest = manifest or json.loads(MANIFEST.read_text())
    lexique_path, output, lexicon_path = Path(lexique_path), Path(output), Path(lexicon_path)
    if output.resolve() in {lexicon_path.resolve(), lexique_path.resolve()}:
        raise ValueError("La sortie ne doit pas remplacer une source")
    actual = file_hash(lexique_path)
    if actual != manifest["lexique"]["sha256"]:
        raise ValueError("SHA-256 Lexique incorrect ; base existante conservée")
    source = sqlite3.connect(lexicon_path.resolve().as_uri() + "?mode=ro", uri=True)
    source.execute("PRAGMA query_only=ON")
    fingerprint, identity = provenance(source, lexicon_path)
    expected = manifest.get("wiktionnaire", {}).get("sha256")
    if expected and identity["source"].get("sha256") != expected:
        source.close()
        raise ValueError("Source Wiktionnaire différente du manifeste")
    output.parent.mkdir(parents=True, exist_ok=True)
    temporary = output.with_name(output.name + f".building-{os.getpid()}")
    temporary.unlink(missing_ok=True)
    db = sqlite3.connect(temporary)
    counts, coverage, tag_counts = Counter(), Counter(), Counter()
    started = time.monotonic()
    try:
        db.execute("PRAGMA journal_mode=OFF")
        db.execute("PRAGMA synchronous=OFF")
        db.execute("PRAGMA cache_size=-32768")
        db.execute("PRAGMA temp_store=FILE")
        db.executescript(SCHEMA)
        with lexique_path.open(encoding="utf-8-sig", newline="") as stream:
            reader = csv.DictReader(stream, delimiter="\t")
            required = {"ortho", "phon", "lemme", "cgram", "genre", "nombre", "nbsyll", "freqlivres", "freqfilms2", "freqlemlivres", "freqlemfilms2"}
            if not required <= set(reader.fieldnames or []):
                raise ValueError("Colonnes Lexique 3.83 absentes")
            for row in reader:
                if not row["ortho"] or not row["lemme"]:
                    raise ValueError("Orthographe ou lemme Lexique absent")
                # PRO:per, ART:def, etc. retain the original category in source_pos.
                pos = POS.get(row["cgram"].split(":")[0], row["cgram"].lower())
                db.execute("INSERT INTO lexique VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)", (
                    reader.line_num - 1, row["ortho"], normalize(row["ortho"]), exact_text(row["ortho"]),
                    row["lemme"], normalize(row["lemme"]), row["cgram"], pos,
                    row["genre"] or None, row["nombre"] or None, row["phon"], number(row["nbsyll"], True),
                    number(row["freqlivres"]), number(row["freqfilms2"]), number(row["freqlemlivres"]), number(row["freqlemfilms2"])))
                counts["lexique_rows"] += 1
                for key in ("phon", "nbsyll", "freqlivres", "freqfilms2"):
                    coverage["lexique_" + key] += bool(row[key])
        for row in source.execute("SELECT id,uid,word,normal,pos,is_form,payload FROM entries ORDER BY id"):
            ident, uid, word, normal, pos, is_form, payload = row
            raw = raw_record(payload)
            tags = source_tags(raw)
            etymology = bool(raw.get("etymology_texts") or raw.get("etymology_text"))
            citation = any(isinstance(e.get("ref"), str) and e["ref"].strip()
                           for obj in [raw, *raw.get("senses", [])] for e in obj.get("examples", []) if isinstance(e, dict))
            word_letters = letters(word)
            db.execute("INSERT INTO entries VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?)", (
                ident, uid, word, normal, exact_text(word), pos, is_form, word_letters, len(word_letters), len(normal),
                anagram_key(word), int(any(not c.isalpha() for c in word)), int(etymology), int(citation)))
            db.executemany("INSERT INTO tags VALUES(?,?,?)", ((kind, tag, ident) for kind, tag in tags))
            tag_counts.update(f"{kind}:{tag}" for kind, tag in tags)
            # Declared inflection pronunciations belong to their own surface,
            # never to the headword currently being indexed.
            rhymes = {key for surface, key in source_rhymes(raw) if exact_text(surface) == exact_text(word)}
            db.executemany("INSERT INTO rhymes VALUES(?,?)", ((key, ident) for key in sorted(rhymes)))
            # Index real glosses, not generic form metadata or etymological text.
            glosses = [g for s in raw.get("senses", []) for g in s.get("glosses", []) if isinstance(g, str)]
            text = "\n".join(glosses)
            if len(text) > 65536:
                counts["definitions_truncated_at_65536"] += 1
                text = text[:65536]
            if text:
                db.execute("INSERT INTO definitions(rowid,text) VALUES(?,?)", (ident, normalize(text)))
                counts["definition_documents"] += 1
            counts["entries"] += 1
            coverage["has_etymology"] += etymology
            coverage["has_citation"] += bool(citation)
            coverage["has_rhyme"] += bool(rhymes)
            coverage["has_register"] += any(k == "register" for k, _ in tags)
            coverage["has_domain"] += any(k == "domain" for k, _ in tags)
            # Counts are evidence mentions, never inferred first-attestation dates.
            evidence, _ = history_evidence(raw, 60)
            coverage["dated_evidence_entries"] += any(e["dates"] for e in evidence)
            if counts["entries"] % 10000 == 0:
                db.commit()
            if progress_every and counts["entries"] % progress_every == 0:
                print(f"Explorateur : {counts['entries']:,} notices ; {time.monotonic()-started:.0f} s", file=sys.stderr, flush=True)
        if not counts["entries"] or not counts["lexique_rows"]:
            raise ValueError("Source vide ; aucune publication")
        print("Explorateur : création des index…", file=sys.stderr, flush=True)
        db.executescript("""
          CREATE INDEX entries_normal ON entries(normal,word);
          CREATE INDEX entries_exact ON entries(exact);
          CREATE INDEX entries_length ON entries(length,normal,word);
          CREATE INDEX entries_normal_length ON entries(normal_length,normal,word);
          CREATE INDEX entries_signature ON entries(signature,normal,word);
          CREATE INDEX entries_pos ON entries(pos,normal,word);
          CREATE INDEX lexique_normal ON lexique(normal,pos);
          CREATE INDEX lexique_exact ON lexique(exact,pos);
          CREATE INDEX lexique_phon ON lexique(phon,normal,pos);
          CREATE INDEX lexique_lemma ON lexique(lemma_normal,normal,pos);
          CREATE INDEX rhymes_entry ON rhymes(entry_id,rhyme);
        """)
        db.execute("INSERT INTO definitions(definitions) VALUES('optimize')")
        counts["lexique_spellings"] = db.execute("SELECT count(DISTINCT exact) FROM lexique").fetchone()[0]
        counts["lexique_lemmas"] = db.execute("SELECT count(DISTINCT lemma_normal) FROM lexique").fetchone()[0]
        counts["lexique_phonemic_forms"] = db.execute("SELECT count(DISTINCT phon) FROM lexique WHERE phon<>''").fetchone()[0]
        coverage["entries_matching_lexique_orthography_pos"] = db.execute("SELECT count(*) FROM entries e WHERE EXISTS(SELECT 1 FROM lexique x WHERE x.normal=e.normal AND x.pos=e.pos)").fetchone()[0]
        metadata = {"version": VERSION, "complete": True, "lexicon_fingerprint": fingerprint,
                    "lexique_sha256": actual, "counts": dict(counts), "coverage": dict(coverage)}
        db.executemany("INSERT INTO metadata VALUES(?,?)", ((k, json.dumps(v, ensure_ascii=False, sort_keys=True)) for k, v in metadata.items()))
        db.execute("ANALYZE")
        db.commit()
        if db.execute("PRAGMA quick_check").fetchone()[0] != "ok":
            raise ValueError("Index SQLite invalide")
        db.close()
        source.close()
        os.replace(temporary, output)
        report = {**metadata, "database_bytes": output.stat().st_size, "database_sha256": file_hash(output),
                  "lexique_source_bytes": lexique_path.stat().st_size, "tags": dict(sorted(tag_counts.items())),
                  "build_seconds": round(time.monotonic() - started, 2),
                  "history_count_scope": "Au plus 60 éléments par notice ; mentions de dates dans références/étymologies, jamais premières attestations.",
                  "sources": {"lexique": manifest["lexique"], "wiktionnaire": identity["source"]}}
        return report
    finally:
        db.close()
        source.close()
        temporary.unlink(missing_ok=True)


def write_json(path, value):
    path = Path(path)
    temporary = path.with_name(path.name + f".tmp-{os.getpid()}")
    temporary.write_text(json.dumps(value, ensure_ascii=False, indent=2, sort_keys=True) + "\n")
    os.replace(temporary, path)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--lexicon", type=Path, default=PREPARED_DATA_DIR / "lexicon.sqlite3")
    parser.add_argument("--input", type=Path, default=CACHE_DIR / "explorer" / "Lexique383.tsv")
    parser.add_argument("--output", type=Path, default=PREPARED_DATA_DIR / "explorer.sqlite3")
    parser.add_argument("--manifest", type=Path, default=MANIFEST)
    parser.add_argument("--verify", action="store_true")
    args = parser.parse_args()
    manifest = json.loads(args.manifest.read_text())
    if args.verify:
        from sillage.lexicon import Lexicon
        from sillage.lexical_explorer import LexicalExplorer
        lexicon = Lexicon(args.lexicon)
        explorer = LexicalExplorer(lexicon, args.output)
        try:
            if explorer.db is None:
                raise ValueError(explorer.message)
            if explorer.metadata.get("lexique_sha256") != manifest["lexique"]["sha256"]:
                raise ValueError("Source Lexique différente du manifeste")
            report_path = args.output.with_name("explorer-report.json")
            if report_path.exists() and json.loads(report_path.read_text()).get("database_sha256") != file_hash(args.output):
                raise ValueError("Empreinte de la base différente du rapport")
            print(json.dumps({"verified": True, "counts": explorer.metadata["counts"]}, ensure_ascii=False))
        finally:
            explorer.close(); lexicon.close()
        return
    download(manifest["lexique"], args.input)
    report = build(args.lexicon, args.input, args.output, manifest)
    write_json(args.output.with_name("explorer-report.json"), report)
    write_json(args.output.with_name("explorer-provenance.json"), {
        "version": VERSION, "license": "CC BY-SA 4.0", "lexicon_fingerprint": report["lexicon_fingerprint"],
        "database_sha256": report["database_sha256"], "sources": report["sources"],
        "modifications": "Notices originales décompressées en flux ; index des graphies, définitions, étiquettes et rimes. Lexique TSV indexé sans estimation ni somme des fréquences. Dates transcrites avec incertitude, sans assertion d’attestation initiale."})
    print(json.dumps({k: report[k] for k in ("database_bytes", "counts", "coverage", "build_seconds")}, ensure_ascii=False, indent=2))


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, sqlite3.Error) as error:
        print(f"Préparation impossible : {error}", file=sys.stderr)
        sys.exit(1)
