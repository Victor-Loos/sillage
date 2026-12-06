"""Importer and public API tests; corpus integration tests run if installed."""
import contextlib
import gzip
import importlib.util
import io
import json
import shutil
from pathlib import Path
import sqlite3
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch
import zlib

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "engine"))
from sillage.paths import DEFAULT_DATA_DIR
from sillage.lexicon import (Lexicon, LexicalQueryError, LexiconUnavailableError,
                            anagram_key, lexical_entry, normalize, rhyme_key)

spec = importlib.util.spec_from_file_location("prepare_lexicon", ROOT / "tools/prepare-lexicon.py")
importer = importlib.util.module_from_spec(spec)
spec.loader.exec_module(importer)


def record(word, gloss="Définition française.", **kwargs):
    return {"word": word, "lang_code": "fr", "pos": "noun", "senses": [{"glosses": [gloss]}], **kwargs}


FIXTURE = [
    record("café", "Boisson préparée avec les graines du caféier.", tags=["masculine"],
           etymology_texts=["De l’italien caffè."],
           forms=[{"form": "cafés", "tags": ["plural"], "ipas": ["ka.fe"]}],
           sounds=[{"ipa": "ka.fe"}], synonyms=[{"word": "petit noir"}],
           antonyms=[{"word": "décaféiné"}],
           related=[{"word": "cafetière"}]),
    record("café", "Établissement où l’on consomme des boissons.", pos="name"),
    record("cafés", senses=[{"glosses": ["Pluriel de café."], "form_of": [{"word": "café"}], "tags": ["form-of", "plural"]}]),
    record("cheval", forms=[]),
    record("chevaux", senses=[{"glosses": ["Pluriel de cheval."], "form_of": [{"word": "cheval"}]}]),
    record("lire", pos="verb", pos_title="Verbe", forms=[
        {"form": "nous lisons", "tags": ["indicative", "present"]},
        {"form": "que je lise", "tags": ["subjunctive", "present"]},
        {"form": "j’ai lu", "tags": ["indicative", "past", "multiword-construction"]}]),
    record("chat", sounds=[{"ipa": "\\ʃa\\"}]),
    record("rat", sounds=[{"ipa": "ʁa"}]),
    record("pont", sounds=[{"ipa": "pɔ̃"}]),
    record("son", sounds=[{"ipa": "sɔ̃"}]),
    record("sonne", sounds=[{"ipa": "sɔn"}]),
    record("chien"),  # no IPA: do not fabricate rhymes
    record("gare"), record("rage"), record("ager"),
    record("cœur"), record("AB%CD"), record("ab_cd"), record('ab"cd'),
    {"word": "cat", "lang_code": "en", "senses": [{"glosses": ["Chat."]}]},
]


class LexiconTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.temp = tempfile.TemporaryDirectory()
        cls.directory = Path(cls.temp.name)
        cls.source = cls.directory / "source.jsonl.gz"
        with gzip.open(cls.source, "wt", encoding="utf-8") as stream:
            for value in FIXTURE:
                stream.write(json.dumps(value, ensure_ascii=False) + "\n")
        cls.path = cls.directory / "lexicon.sqlite3"
        with contextlib.redirect_stderr(io.StringIO()):
            cls.report = importer.import_corpus(cls.source, cls.path, progress_every=0)

    @classmethod
    def tearDownClass(cls):
        cls.temp.cleanup()

    def setUp(self):
        self.lexicon = Lexicon(self.directory)

    def tearDown(self):
        self.lexicon.close()

    def test_actual_import_language_filter_and_counts(self):
        self.assertEqual(self.lexicon.total_entries, len(FIXTURE) - 1)
        self.assertEqual(self.report["counts"]["skipped_other_languages"], 1)
        self.assertEqual(self.lexicon.lookup("cat")["entries"], [])
        self.assertEqual(self.lexicon.metadata()["source"]["sha256"], importer.file_hash(self.source))

    def test_accent_case_unicode_and_ligature(self):
        self.assertEqual(normalize(" CŒUR ’ ÉTÉ "), "coeur ' ete")
        self.assertTrue(self.lexicon.lookup("CAFE\u0301")["entries"])
        self.assertEqual(self.lexicon.search("coeu")["words"], ["cœur"])

    def test_inflected_forms_have_direct_and_lemma_entries(self):
        entries = self.lexicon.lookup("cafés")["entries"]
        self.assertEqual(entries[0]["word"], "cafés")
        self.assertIn("café", [e["word"] for e in entries])
        # No declared plural on cheval: explicit form_of still resolves it.
        self.assertEqual({e["word"] for e in self.lexicon.lookup("chevaux")["entries"]}, {"cheval", "chevaux"})
        self.assertEqual(self.lexicon.lookup("lisons")["entries"][0]["word"], "lire")
        self.assertEqual(self.lexicon.lookup("lise")["entries"][0]["word"], "lire")

    def test_protocol_preserves_real_fields_and_provenance(self):
        entry = self.lexicon.lookup("café")["entries"][0]
        self.assertEqual(entry["gender"], "masculin")
        self.assertEqual(entry["synonyms"], ["petit noir"])
        self.assertEqual(entry["antonyms"], ["décaféiné"])
        self.assertEqual(entry["related"], ["cafetière"])
        self.assertEqual(entry["etymology"], "De l’italien caffè.")
        self.assertEqual(entry["license"], "CC BY-SA 4.0")
        self.assertIn("caf%C3%A9#fr", entry["sourceURL"])
        self.assertEqual(set(entry), {"id", "word", "partOfSpeech", "gender", "pronunciation", "definitions", "examples", "synonyms", "antonyms", "etymology", "related", "forms", "source", "sourceURL", "license"})

    def test_sense_relations_examples_attribution_and_register(self):
        raw = record("salut", senses=[{"glosses": ["Formule de salutation."], "tags": ["colloquial"], "synonyms": [{"word": "bonjour"}], "examples": [{"text": "Salut, Léa !", "ref": "Exemple original, 2026"}]}])
        entry = lexical_entry(raw)
        self.assertEqual(entry["synonyms"], ["bonjour"])
        self.assertEqual(entry["examples"], ["Salut, Léa ! (Exemple original, 2026)"])
        self.assertEqual(entry["definitions"], ["(familier) Formule de salutation."])
        self.assertIsNone(entry["etymology"])

    def test_prefix_and_contains_are_literal_not_sql_or_fts(self):
        self.assertIn("café", self.lexicon.search("CAFE")["words"])
        self.assertIn("café", self.lexicon.search("afé", mode="contains")["words"])
        self.assertIn("café", self.lexicon.search("f", mode="contains")["words"])
        self.assertIn("café", self.lexicon.search("af", mode="contains")["words"])
        self.assertEqual(self.lexicon.search("%", mode="contains")["words"], ["AB%CD"])
        self.assertEqual(self.lexicon.search("_", mode="contains")["words"], ["ab_cd"])
        self.assertEqual(self.lexicon.search('b"c', mode="contains")["words"], ['ab"cd'])
        self.assertEqual(self.lexicon.search('" OR *', mode="contains")["words"], [])

    def test_rhymes_are_phonetic_and_distinguish_nasal_vowels(self):
        self.assertIn("rat", self.lexicon.search("chat", mode="rhyme")["words"])
        self.assertIn("son", self.lexicon.search("pont", mode="rhyme")["words"])
        self.assertNotIn("sonne", self.lexicon.search("pont", mode="rhyme")["words"])
        self.assertEqual(self.lexicon.search("chien", mode="rhyme")["words"], [])
        self.assertEqual(rhyme_key("\\ʁə.mɛd\\"), "ɛd")
        self.assertNotEqual(rhyme_key("pɔ̃"), rhyme_key("pɔn"))

    def test_broad_matches_stop_in_alphabetical_index_without_losing_literal_semantics(self):
        with patch("sillage.lexicon._BROAD_MATCHES", 1):
            self.assertEqual(self.lexicon.search("a", mode="contains", limit=3)["words"], ['ab"cd', "AB%CD", "ab_cd"])
            self.assertEqual(self.lexicon.search("caf", mode="contains")["words"], ["café", "cafés"])
            self.assertEqual(self.lexicon.search("chat", mode="rhyme")["words"], ["rat"])
            self.assertEqual(self.lexicon.search("pont", mode="rhyme")["words"], ["son"])

    def test_anagrams_exact_multiset_not_same_letters_only(self):
        self.assertEqual(anagram_key("Égare"), anagram_key("agrée"))
        self.assertEqual(set(self.lexicon.search("gare", mode="anagram")["words"]), {"rage", "ager"})
        self.assertEqual(self.lexicon.search("garre", mode="anagram")["words"], [])

    def test_limits_empty_and_invalid(self):
        for mode in ("prefix", "contains", "rhyme", "anagram"):
            self.assertEqual(self.lexicon.search(" ", mode=mode)["words"], [])
            self.assertEqual(self.lexicon.search("a", mode=mode, limit=0)["words"], [])
        self.assertEqual(len(self.lexicon.search("ca", limit=1)["words"]), 1)
        for kwargs in ({"mode": "bogus"}, {"limit": "30"}, {"limit": True}):
            with self.assertRaises(ValueError):
                self.lexicon.search("café", **kwargs)
        for invalid in (None, "x" * 257, "\x00", "\ud800"):
            with self.assertRaises(ValueError):
                self.lexicon.lookup(invalid)

    def test_invalid_queries_are_typed_separately_from_unavailable_corpus(self):
        for mode in ([], {}, None, 'invalid'):
            with self.subTest(mode=mode), self.assertRaises(LexicalQueryError):
                self.lexicon.search('café', mode=mode)
        for query in ('???', 'a'*49, 'ch*t'):
            with self.subTest(query=query), self.assertRaises(LexicalQueryError):
                self.lexicon.search(query, mode='anagram_wildcard')
        for value in (None, '\x00', '\ud800', 'a'*257):
            with self.subTest(value=repr(value)), self.assertRaises(LexicalQueryError):
                self.lexicon.lookup(value)
        with tempfile.TemporaryDirectory() as tmp:
            broken = Path(tmp) / 'lexicon.sqlite3'
            broken.write_bytes(b'not a sqlite database')
            with self.assertRaises(LexiconUnavailableError):
                Lexicon(tmp)

    def test_corrupt_metadata_and_stored_notice_are_not_query_errors(self):
        with tempfile.TemporaryDirectory() as tmp:
            target = Path(tmp) / 'lexicon.sqlite3'
            for column, value in (('schema_version', '0'), ('source', '{')):
                shutil.copy2(self.path, target)
                with sqlite3.connect(target) as writer:
                    writer.execute('UPDATE metadata SET value=? WHERE key=?', (value, column))
                with self.subTest(metadata=column), self.assertRaises(LexiconUnavailableError):
                    Lexicon(tmp)
            for payload in (b'not-zlib', zlib.compress(b'{'), zlib.compress(b'[]')):
                shutil.copy2(self.path, target)
                with sqlite3.connect(target) as writer:
                    writer.execute('UPDATE entries SET payload=? WHERE normal=?', (payload, 'cafe'))
                with Lexicon(tmp) as lexicon, self.subTest(payload=payload), self.assertRaises(LexiconUnavailableError):
                    lexicon.lookup('café')

    def test_source_only_conjugation_fallback(self):
        tables = self.lexicon.conjugate("lire")["tables"]
        present = next(t for t in tables if t["mood"] == "Indicatif" and t["tense"] == "Présent")
        self.assertEqual(present["forms"], [{"pronoun": "nous", "form": "lisons"}])
        self.assertTrue(any(t["tense"] == "Passé composé" for t in tables))
        self.assertEqual(self.lexicon.conjugate("inventer-un-verbe")["tables"], [])
        self.assertEqual(self.lexicon.conjugate("lisons")["tables"], [])

    def test_no_database_is_explicit_and_not_created(self):
        path = self.directory / "missing"
        with Lexicon(path) as missing:
            self.assertEqual(missing.total_entries, 0)
            self.assertIn("absent", missing.status()["source"])
            self.assertEqual(missing.lookup("chat")["entries"], [])
        self.assertFalse(path.exists())

    def test_database_is_read_only_and_raw_notice_retained(self):
        with self.assertRaises(sqlite3.OperationalError):
            self.lexicon._db.execute("DELETE FROM entries")
        raw = json.loads(zlib.decompress(self.lexicon._db.execute("SELECT payload FROM entries WHERE id=1").fetchone()[0]))
        self.assertEqual(raw, FIXTURE[0])
        self.assertEqual(self.lexicon._db.execute("PRAGMA quick_check").fetchone()[0], "ok")

    def test_reproducible_import_and_failure_does_not_replace_database(self):
        duplicate = self.directory / "duplicate.sqlite3"
        with contextlib.redirect_stderr(io.StringIO()):
            report = importer.import_corpus(self.source, duplicate, progress_every=0)
        self.assertEqual(report["database_sha256"], self.report["database_sha256"])
        before = importer.file_hash(duplicate)
        invalid = self.directory / "bad.jsonl"
        invalid.write_text(json.dumps(FIXTURE[0]) + "\n{bad}\n")
        with self.assertRaisesRegex(ValueError, "ligne 2"):
            importer.import_corpus(invalid, duplicate, progress_every=0)
        self.assertEqual(importer.file_hash(duplicate), before)
        with self.assertRaisesRegex(ValueError, "SHA-256"):
            importer.import_corpus(self.source, duplicate, expected_sha256="wrong")
        self.assertEqual(importer.file_hash(duplicate), before)

    def test_import_consumes_records_by_iteration_only(self):
        # The decompressed corpus reader deliberately has no read() method.
        class LinesOnly:
            def __enter__(self):
                return iter(json.dumps(r, ensure_ascii=False).encode() + b"\n" for r in FIXTURE)

            def __exit__(self, *_):
                pass

        path = self.directory / "streamed.sqlite3"
        with patch.object(importer, "open_jsonl", return_value=LinesOnly()), contextlib.redirect_stderr(io.StringIO()):
            report = importer.import_corpus(self.source, path, progress_every=0)
        self.assertEqual(report["counts"]["entries"], len(FIXTURE) - 1)

    def test_cli_custom_lock_is_honored_for_custom_archive_path(self):
        lock = self.directory / "custom-lock.json"
        lock.write_text(json.dumps({"sha256": importer.file_hash(self.source), "dump_date": "fixture-version"}))
        path = self.directory / "cli.sqlite3"
        command = [sys.executable, str(ROOT / "tools/prepare-lexicon.py"),
                   "--input", str(self.source), "--output", str(path), "--source-lock", str(lock)]
        result = subprocess.run(command, capture_output=True, text=True, timeout=30)
        self.assertEqual(result.returncode, 0, result.stderr)
        with Lexicon(path) as built:
            self.assertEqual(built.metadata()["source"]["dump_date"], "fixture-version")
        previous = importer.file_hash(path)
        lock.write_text(json.dumps({"sha256": "wrong"}))
        result = subprocess.run(command, capture_output=True, text=True, timeout=30)
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(importer.file_hash(path), previous)

    def test_identical_source_records_do_not_duplicate_protocol_ids(self):
        source = self.directory / "duplicates.jsonl"
        line = json.dumps(FIXTURE[0], ensure_ascii=False) + "\n"
        source.write_text(line + line)
        path = self.directory / "duplicates.sqlite3"
        with contextlib.redirect_stderr(io.StringIO()):
            importer.import_corpus(source, path, progress_every=0)
        with Lexicon(path) as built:
            self.assertEqual(built.total_entries, 2)  # faithful source-record count
            self.assertEqual(len(built.lookup("café")["entries"]), 1)

    def test_indexes_serve_query_paths(self):
        plans = [[tuple(r) for r in self.lexicon._db.execute("EXPLAIN QUERY PLAN " + q, a)] for q, a in [
            ("SELECT word FROM words WHERE normal>=? AND normal<? ORDER BY normal,word LIMIT 30", ("ca", "cb")),
            ("SELECT word FROM words WHERE signature=? ORDER BY priority,normal,word LIMIT 30", ("aegr",)),
            ("SELECT rowid FROM word_fts WHERE word_fts MATCH ?", ('"caf"',)),
            ("SELECT rowid FROM short_fts WHERE short_fts MATCH ?", ("g61",))]]
        self.assertIn("words_normal", str(plans[0]))
        self.assertIn("words_signature", str(plans[1]))
        self.assertIn("VIRTUAL TABLE INDEX", str(plans[2]))
        self.assertIn("VIRTUAL TABLE INDEX", str(plans[3]))


@unittest.skipUnless((DEFAULT_DATA_DIR / "lexicon.sqlite3").is_file(), "Corpus complet non installé")
class InstalledCorpusTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.lexicon = Lexicon(DEFAULT_DATA_DIR)

    @classmethod
    def tearDownClass(cls):
        cls.lexicon.close()

    def test_large_french_corpus_and_definitions(self):
        self.assertGreater(self.lexicon.total_entries, 1_000_000)
        for word in ("bonjour", "manger", "anticonstitutionnellement", "chevaux", "heureux", "cœur"):
            entries = self.lexicon.lookup(word)["entries"]
            self.assertTrue(entries, word)
            self.assertTrue(any(e["definitions"] for e in entries), word)
            self.assertTrue(all(e["license"] == "CC BY-SA 4.0" for e in entries))
        self.assertTrue(self.lexicon.metadata()["complete"])

    def test_real_search_modes_and_forms(self):
        self.assertTrue(self.lexicon.search("ecol")["words"])
        self.assertIn("cœur", self.lexicon.search("coeur", mode="contains", limit=200)["words"])
        self.assertIn("chien", self.lexicon.search("niche", mode="anagram", limit=200)["words"])
        self.assertTrue(self.lexicon.search("amour", mode="rhyme")["words"])
        self.assertIn("aller", [e["word"] for e in self.lexicon.lookup("irions")["entries"]])

    def test_rich_fields_are_present_in_actual_source_and_api(self):
        coverage = self.lexicon.metadata()["entries_with"]
        for field, minimum in {"definitions": 1_000_000, "examples": 100_000,
                               "synonyms": 10_000, "antonyms": 1_000,
                               "etymology": 100_000, "pronunciation": 1_000_000,
                               "forms": 100_000}.items():
            self.assertGreater(coverage[field], minimum, field)
        entries = [e for word in ("grand", "heureux", "manger", "accueil", "lire")
                   for e in self.lexicon.lookup(word)["entries"]]
        for field in ("definitions", "examples", "synonyms", "antonyms", "etymology", "pronunciation", "forms"):
            self.assertTrue(any(e[field] for e in entries), field)

    def test_server_jsonl_contract_with_real_corpus_and_guides(self):
        script = ROOT / "engine/sillage/server.py"
        if not script.is_file():
            self.skipTest("Serveur de l’agent moteur non installé")
        requests = [
            {"id": "lookup", "op": "lookup", "params": {"word": "chevaux"}},
            {"id": "anagram", "op": "search", "params": {"query": "niche", "mode": "anagram", "limit": 200}},
            {"id": "guides", "op": "guides", "params": {"query": "accords"}},
            "{bad json}",
            {"id": "after-error", "op": "search", "params": {"query": "ecol", "mode": "prefix"}},
        ]
        data = "\n".join(r if isinstance(r, str) else json.dumps(r) for r in requests) + "\n"
        process = subprocess.run([sys.executable, str(script), "--stdio", "--data-dir", str(DEFAULT_DATA_DIR)],
                                 input=data, capture_output=True, text=True, timeout=60)
        self.assertEqual(process.returncode, 0, process.stderr)
        responses = [json.loads(line) for line in process.stdout.splitlines()]
        self.assertEqual(len(responses), len(requests))
        self.assertEqual(responses[0]["result"]["totalEntries"], self.lexicon.total_entries)
        self.assertTrue(responses[0]["result"]["entries"])
        self.assertIn("chien", responses[1]["result"]["words"])
        self.assertEqual(responses[2]["result"]["articles"][0]["id"], "accords")
        self.assertEqual(responses[3]["error"]["code"], "INVALID_JSON")
        self.assertEqual(responses[4]["id"], "after-error")
        self.assertTrue(responses[4]["result"]["words"])


if __name__ == "__main__":
    unittest.main()
