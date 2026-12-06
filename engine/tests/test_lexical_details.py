"""Usage evidence, isolation, bounded access and atomic publication tests."""
import contextlib
import importlib.util
import io
import json
from pathlib import Path
import sqlite3
import sys
import tempfile
import unittest
from unittest.mock import patch
import zlib

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "engine"))
from sillage.lexicon import Lexicon, normalize
from sillage.lexical_details import lexical_details, MAX_TEXT, MAX_SENTENCES, tokens


def load(name, filename):
    spec = importlib.util.spec_from_file_location(name, ROOT / "tools" / filename)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


builder = load("prepare_usage", "prepare-usage-index.py")


class DetailsTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.directory = Path(self.temp.name)
        self.path = self.directory / "lexicon.sqlite3"
        self.output = self.directory / "usage.sqlite3"
        db = sqlite3.connect(self.path)
        db.executescript("""
          CREATE TABLE metadata(key TEXT PRIMARY KEY,value TEXT);
          CREATE TABLE entries(id INTEGER PRIMARY KEY,uid TEXT,word TEXT,normal TEXT,is_form INTEGER,payload BLOB);
          CREATE INDEX entries_normal ON entries(normal,is_form,id);
          CREATE TABLE aliases(normal TEXT,entry_id INTEGER,PRIMARY KEY(normal,entry_id));
          CREATE TABLE lemma_links(entry_id INTEGER,lemma TEXT,PRIMARY KEY(entry_id,lemma));
        """)
        meta = {"schema_version": 1, "complete": True, "counts": {"entries": 4},
                "source": {"sha256": "a" * 64, "license": "CC BY-SA 4.0"}}
        db.executemany("INSERT INTO metadata VALUES(?,?)", ((k,json.dumps(v)) for k,v in meta.items()))
        data = [
            {"word": "café", "derived": [{"word": "caféier"}], "related": [{"word": "tasse"}],
             "examples": [{"text": "Le café brûlant, café délicieux.", "ref": "Référence conservée"},
                          {"text": "Le café brûlant sans référence."}],
             "senses": [{"examples": [{"text": "Le café brûlant, café délicieux.", "ref": "Référence conservée"}]}]},
            {"word": "café", "derived": [{"word": "café-concert"}],
             "senses": [{"examples": [{"text": "Un café musical.", "ref": "Autre référence"}]}]},
            {"word": "cafés", "senses": [{"form_of": [{"word": "café"}]}]},
            {"word": "tasse", "examples": [{"text": "L’été, un café brûlant accompagne une tasse."},
                                           {"text": "Le café " + "x" * MAX_TEXT}]}]
        for i, raw in enumerate(data, 1):
            db.execute("INSERT INTO entries VALUES(?,?,?,?,?,?)", (i, f"uid-{i}", raw["word"], normalize(raw["word"]), int(i==3), zlib.compress(json.dumps(raw).encode())))
        db.execute("INSERT INTO aliases VALUES('cafes',1)")
        db.execute("INSERT INTO lemma_links VALUES(3,'cafe')")
        db.commit()
        db.close()
        self.lexicon = Lexicon(self.directory)

    def tearDown(self):
        self.lexicon.close()
        self.temp.cleanup()

    def build(self):
        with contextlib.redirect_stderr(io.StringIO()):
            return builder.build(self.path, self.output, progress_every=0)

    def test_selected_homograph_and_honest_fallback(self):
        result = lexical_details(self.lexicon, "CAFE\u0301", "uid-1")
        self.assertEqual([c["reference"] for c in result["citations"]], ["Référence conservée"])
        self.assertEqual({f["word"] for f in result["families"]}, {"caféier", "tasse"})
        self.assertNotIn("café-concert", str(result))
        self.assertIn("caf%C3%A9#fr", result["citations"][0]["sourceURL"])
        self.assertIn("Repli", result["scope"])
        self.assertIsNotNone(result["message"])
        self.assertEqual(next(c["count"] for c in result["cooccurrences"] if c["word"] == "brulant"), 2)

    def test_inflection_alias_and_explicit_lemma_selection(self):
        self.assertEqual(len(lexical_details(self.lexicon, "cafés", "uid-1")["citations"]), 1)
        self.assertEqual(lexical_details(self.lexicon, "cafés", "uid-3")["families"], [])
        self.assertEqual(lexical_details(self.lexicon, "tasse", "uid-1")["citations"], [])

    def test_real_concordance_index_and_scope(self):
        report = self.build()
        self.assertEqual(report["counts"]["entries_scanned"], 4)
        self.assertEqual(report["counts"]["sentences"], 4)
        self.assertEqual(report["counts"]["examples_over_text_limit"], 1)
        result = lexical_details(self.lexicon, "café", "uid-1")
        self.assertIsNone(result["message"])
        self.assertIn("homographes confondus", result["scope"])
        self.assertEqual(next(c["count"] for c in result["cooccurrences"] if c["word"] == "brulant"), 3)
        self.assertNotIn("Autre référence", str(result["citations"]))
        self.assertTrue(any("L’été" in s for c in result["cooccurrences"] for s in c["examples"]))
        with sqlite3.connect(self.output) as db:
            plan = str(db.execute("EXPLAIN QUERY PLAN SELECT s.text FROM postings p JOIN sentences s ON s.id=p.sentence_id WHERE p.token=? ORDER BY p.sentence_id LIMIT ?", ("cafe",1000)).fetchall())
            self.assertIn("SEARCH p USING PRIMARY KEY", plan)
            self.assertNotIn("SCAN", plan)
            with self.assertRaises(sqlite3.OperationalError):
                ro = sqlite3.connect(self.output.as_uri()+"?mode=ro",uri=True)
                try:
                    ro.execute("DELETE FROM sentences")
                finally:
                    ro.close()

    def test_version_and_provenance_mismatch_fallback(self):
        self.build()
        with sqlite3.connect(self.output) as db:
            db.execute("UPDATE metadata SET value='999' WHERE key='version'")
        self.assertIn("incompatible", lexical_details(self.lexicon,"café")["message"])
        self.build()
        with sqlite3.connect(self.output) as db:
            db.execute("UPDATE metadata SET value='\"wrong\"' WHERE key='lexicon_fingerprint'")
        self.assertIn("incompatible", lexical_details(self.lexicon,"café")["message"])
        self.output.write_bytes(b"not sqlite")
        self.assertIn("illisible", lexical_details(self.lexicon,"café")["message"])

    def test_provenance_tracks_source_but_allows_file_copy(self):
        import shutil
        self.build()
        copied = self.directory / "copied"
        copied.mkdir()
        # copyfile deliberately does not preserve the source timestamp.
        shutil.copyfile(self.path, copied / self.path.name)
        shutil.copyfile(self.output, copied / self.output.name)
        with Lexicon(copied) as lexicon:
            self.assertIsNone(lexical_details(lexicon, "café")["message"])
        with sqlite3.connect(self.path) as db:
            db.execute("UPDATE metadata SET value=? WHERE key='source'",
                       (json.dumps({"sha256": "b"*64}),))
        self.assertIn("incompatible", lexical_details(self.lexicon, "café")["message"])

    def test_atomic_failure_preserves_previous_index(self):
        self.build()
        before = self.output.read_bytes()
        with patch.object(builder, "raw_record", side_effect=ValueError("corrupt")):
            with self.assertRaises(ValueError):
                self.build()
        self.assertEqual(before, self.output.read_bytes())
        self.assertEqual(list(self.directory.glob("*.building-*")), [])

    def test_bounded_queries_and_examples(self):
        self.build()
        with sqlite3.connect(self.output) as db:
            db.executemany("INSERT INTO sentences VALUES(?,?,?,?)", ((n,"uid", "mot", "Café borné.") for n in range(100, 1200)))
            db.executemany("INSERT INTO postings VALUES(?,?)", (("cafe",n) for n in range(100, 1200)))
        result = lexical_details(self.lexicon,"café",limit=100000)
        self.assertIn(f"{MAX_SENTENCES} exemples examinés", result["scope"])
        self.assertLessEqual(len(result["cooccurrences"]),60)
        self.assertTrue(all(len(c["examples"]) <= 2 for c in result["cooccurrences"]))
        self.assertTrue(all(c["count"] <= MAX_SENTENCES for c in result["cooccurrences"]))
        statements = []
        self.lexicon._db.set_trace_callback(statements.append)
        lexical_details(self.lexicon,"café")
        self.assertTrue(all("LIMIT" in s for s in statements if "payload" in s))

    def test_empty_unknown_unavailable_unicode_and_input_limits(self):
        self.assertEqual(tokens("L’ÉTE\u0301, cœur — 😀 été"), ("ete", "coeur"))
        for word in ("", "inconnu", "😀"):
            result = lexical_details(self.lexicon,word)
            self.assertFalse(result["families"] or result["citations"] or result["cooccurrences"])
        self.assertIn("token simple",lexical_details(self.lexicon,"café chaud")["message"])
        self.assertEqual(lexical_details(self.lexicon,"café",limit=0)["citations"],[])
        for limit in (True, 1.5, "2"):
            with self.assertRaises(ValueError):
                lexical_details(self.lexicon,"café",limit=limit)
        for word in ("x"*257, "\x00", "\ud800"):
            with self.assertRaises(ValueError):
                lexical_details(self.lexicon,word)
        with Lexicon(self.directory / "absent") as missing:
            self.assertIn("absent", lexical_details(missing,"café")["message"])

    def test_repeated_text_keeps_referenced_citation(self):
        # An unreferenced example must not suppress a later real reference.
        with sqlite3.connect(self.path) as db:
            raw = {"word": "tasse", "examples": [{"text": "Une tasse."}],
                   "senses": [{"examples": [{"text": "Une tasse.", "ref": "Source attestée"}]}]}
            db.execute("UPDATE entries SET payload=? WHERE id=4", (zlib.compress(json.dumps(raw).encode()),))
        result = lexical_details(self.lexicon, "tasse")
        self.assertEqual([c["reference"] for c in result["citations"]], ["Source attestée"])

    def test_invalid_record_shapes_are_skipped_and_builder_keeps_prior_index(self):
        self.build()
        previous = self.output.read_bytes()
        for raw in ({"word": "café", "senses": [None]},
                    {"word": "café", "examples": None}, {"word": ["café"]}):
            with self.subTest(raw=raw):
                with sqlite3.connect(self.path) as db:
                    db.execute("UPDATE entries SET payload=? WHERE id=1",
                               (zlib.compress(json.dumps(raw).encode()),))
                result = lexical_details(self.lexicon, "café", "uid-1")
                self.assertIn("1 notice(s) illisible(s)", result["message"])
                self.assertEqual(result["families"], [])
                with self.assertRaises(ValueError):
                    self.build()
                self.assertEqual(self.output.read_bytes(), previous)

    def test_invalid_indexed_text_uses_bounded_local_fallback(self):
        self.build()
        for text in ("café " + "x" * (MAX_TEXT + 1), b"not text",
                     "café " + " ".join("mot" + chr(97 + i // 26) + chr(97 + i % 26) for i in range(130))):
            with self.subTest(text_type=type(text)):
                with sqlite3.connect(self.output) as db:
                    db.execute("UPDATE sentences SET text=? WHERE id=1", (text,))
                result = lexical_details(self.lexicon, "café", "uid-1")
                self.assertIn("incompatible", result["message"])
                self.assertIn("Repli", result["scope"])
                self.assertEqual(next(c["count"] for c in result["cooccurrences"]
                                      if c["word"] == "brulant"), 2)

    def test_record_selection_stops_loading_payloads_at_64(self):
        from sillage.lexical_details import _records, MAX_ENTRIES
        payload = zlib.compress(json.dumps({"word": "café"}).encode())
        with sqlite3.connect(self.path) as db:
            db.executemany("INSERT INTO entries VALUES(?,?,?,?,?,?)",
                           ((i, f"uid-{i}", "café", "cafe", 0, payload) for i in range(10, 110)))
        statements = []
        self.lexicon._db.set_trace_callback(statements.append)
        rows = _records(self.lexicon, "cafe")
        self.assertEqual(len(rows), MAX_ENTRIES)
        payload_queries = [s for s in statements if "payload" in s]
        self.assertEqual(len(payload_queries), 1)
        self.assertIn("substr(payload,1,", payload_queries[0])

    def test_overlapping_aliases_and_lemma_links_load_each_payload_once(self):
        from sillage.lexical_details import _records
        statements = []
        self.lexicon._db.set_trace_callback(statements.append)
        rows = _records(self.lexicon, "cafes")
        self.assertEqual([row[1] for row in rows], ["uid-3", "uid-1", "uid-2"])
        self.assertEqual(len([sql for sql in statements if "payload" in sql]), 1)
        self.assertEqual(len(rows), len({row[0] for row in rows}))

    def test_indexed_concordance_tokenization_is_reused(self):
        self.build()
        with sqlite3.connect(self.output) as db:
            selected_texts = [r[0] for r in db.execute(
                "SELECT s.text FROM postings p JOIN sentences s ON s.id=p.sentence_id "
                "WHERE p.token='cafe' ORDER BY p.sentence_id LIMIT 1000")]
        expected = lexical_details(self.lexicon, "café", "uid-2")
        # One local fallback example is prepared, then each indexed example is
        # tokenized once for both validation and exact pair counting.
        with patch("sillage.lexical_details.tokens", wraps=tokens) as tokenize:
            result = lexical_details(self.lexicon, "café", "uid-2")
        self.assertEqual(result, expected)
        self.assertEqual([call.args[0] for call in tokenize.call_args_list], ["Un café musical.", *selected_texts, "café"])

    def test_invalid_source_metadata_falls_back(self):
        self.build()
        with sqlite3.connect(self.path) as db:
            db.execute("UPDATE metadata SET value='[]' WHERE key='source'")
        self.assertIn("incompatible", lexical_details(self.lexicon, "café")["message"])

    def test_no_prefix_inferred_family_and_reproducible_build(self):
        self.build()
        first = self.output.read_bytes()
        self.build()
        self.assertEqual(first,self.output.read_bytes())
        self.assertEqual(lexical_details(self.lexicon,"caf")["families"],[])
        self.assertEqual(lexical_details(self.lexicon,"tasse")["families"],[])


if __name__ == "__main__":
    unittest.main()
