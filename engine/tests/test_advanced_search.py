"""Real SQLite searches, including literal metacharacters and bounded scans."""
import contextlib
import importlib.util
import io
import json
from pathlib import Path
import sqlite3
import sys
import tempfile
import time
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "engine"))
from sillage.lexicon import Lexicon, LexicalQueryError, SearchTooBroadError, LexiconUnavailableError

spec = importlib.util.spec_from_file_location("advanced_search_importer", ROOT / "tools/prepare-lexicon.py")
importer = importlib.util.module_from_spec(spec)
spec.loader.exec_module(importer)


class AdvancedSearchTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.directory = tempfile.TemporaryDirectory()
        cls.root = Path(cls.directory.name)
        source = cls.root / "source.jsonl"
        words = ["café", "cafés", "carafe", "café?", "[café]", "café*", "chat", "chut",
                 "tache", "tâche", "école", "colée", "gare", "rage", "ager", "cœur",
                 "sœur", "œuf", "ab%", "a_b", "a[b]", 'quot"e']
        source.write_text("\n".join(json.dumps({"word": word, "lang_code": "fr", "pos": "noun",
                                               "senses": [{"glosses": ["Notice de test."]}]},
                                              ensure_ascii=False) for word in words), encoding="utf-8")
        with contextlib.redirect_stderr(io.StringIO()):
            importer.import_corpus(source, cls.root / "lexicon.sqlite3", progress_every=0)

    @classmethod
    def tearDownClass(cls):
        cls.directory.cleanup()

    def setUp(self):
        self.lexicon = Lexicon(self.root)

    def tearDown(self):
        self.lexicon.close()

    def words(self, query, mode):
        return set(self.lexicon.search(query, mode=mode, limit=200)["words"])

    def test_exact_and_suffix_use_normalized_whole_spelling(self):
        self.assertEqual(self.words(" CAFE\u0301 ", "exact"), {"café"})
        self.assertEqual(self.words("CHE", "suffix"), {"tache", "tâche"})
        self.assertEqual(self.words("œur", "suffix"), {"cœur", "sœur"})
        self.assertEqual(self.words("afé", "suffix"), {"café", "carafe"})

    def test_suffix_metacharacters_are_literal(self):
        for query, expected in [("?", {"café?"}), ("*", {"café*"}), ("%", {"ab%"}),
                                ("]", {"[café]", "a[b]"}), ("_b", {"a_b"})]:
            with self.subTest(query=query):
                self.assertEqual(self.words(query, "suffix"), expected)

    def test_patterns_match_entire_words_and_only_star_question_are_operators(self):
        self.assertEqual(self.words("caf?", "pattern"), {"café"})
        self.assertEqual(self.words("CAFE?", "pattern"), {"cafés", "café?", "café*"})
        self.assertEqual(self.words("[cafe]", "pattern"), {"[café]"})
        self.assertEqual(self.words("*che", "pattern"), {"tache", "tâche"})
        self.assertEqual(self.words("a[b]", "pattern"), {"a[b]"})
        self.assertEqual(self.words('quot"?', "pattern"), {'quot"e'})
        self.assertEqual(self.words("* OR 1=1 --", "pattern"), set())

    def test_anagram_jokers_respect_multiplicity_accents_and_ligatures(self):
        self.assertEqual(self.words("CH?T", "anagram_wildcard"), {"chat", "chut"})
        self.assertEqual(self.words("ga??", "anagram_wildcard"), {"gare", "rage", "ager"})
        self.assertEqual(self.words("gaa?", "anagram_wildcard"), set())
        self.assertEqual(self.words("t?che", "anagram_wildcard"), {"tache", "tâche"})
        self.assertEqual(self.words("co?ur", "anagram_wildcard"), {"cœur"})
        self.assertEqual(self.words("œ?f", "anagram_wildcard"), {"œuf"})
        self.assertEqual(self.words("gare", "anagram_wildcard"), {"rage", "ager"})

    def test_invalid_jokers_and_limits(self):
        for query in ("ch???", "ch*t", "a" * 49):
            with self.subTest(query=query), self.assertRaises(LexicalQueryError):
                self.lexicon.search(query, mode="anagram_wildcard")
        for mode in ("exact", "suffix", "pattern", "anagram_wildcard"):
            self.assertEqual(self.lexicon.search("", mode=mode)["words"], [])
            self.assertEqual(self.lexicon.search("caf*", mode="pattern", limit=0)["words"], [])
        self.assertEqual(len(self.lexicon.search("caf*", mode="pattern", limit=1)["words"]), 1)

    def test_timeout_is_explicit_and_does_not_poison_the_connection(self):
        with patch("sillage.lexicon._SEARCH_SECONDS", 0), patch("sillage.lexicon._SEARCH_STEPS", 1):
            with self.assertRaisesRegex(SearchTooBroadError, "Recherche trop large"):
                self.lexicon.search("*", mode="pattern")
        self.assertEqual(self.words("café", "exact"), {"café"})
        self.assertIn("café", self.lexicon.search("caf")["words"])

    def test_writer_lock_is_explicit_and_does_not_bypass_the_search_budget(self):
        self.lexicon._db.execute('PRAGMA busy_timeout=50')
        with sqlite3.connect(self.root / 'lexicon.sqlite3') as writer:
            writer.execute('BEGIN EXCLUSIVE')
            for mode, query in [('exact', 'café'), ('suffix', 'che'), ('pattern', 'caf*'),
                                ('anagram_wildcard', 'ch?t'), ('prefix', 'caf'),
                                ('contains', 'af'), ('anagram', 'gare'), ('rhyme', 'chat')]:
                with self.subTest(mode=mode):
                    started = time.monotonic()
                    with self.assertRaisesRegex(LexiconUnavailableError, 'verrouillé'):
                        self.lexicon.search(query, mode=mode)
                    self.assertLess(time.monotonic() - started, 0.5)
                    self.assertEqual(self.lexicon._db.execute('PRAGMA busy_timeout').fetchone()[0], 50)
        self.assertEqual(self.words('café', 'exact'), {'café'})

    def test_existing_search_modes_share_the_time_budget(self):
        for mode, query in [('prefix', 'caf'), ('contains', 'af'), ('anagram', 'gare'), ('rhyme', 'chat')]:
            with self.subTest(mode=mode), patch('sillage.lexicon._SEARCH_SECONDS', 0), \
                    patch('sillage.lexicon._SEARCH_STEPS', 1):
                with self.assertRaisesRegex(SearchTooBroadError, 'Recherche trop large'):
                    self.lexicon.search(query, mode=mode)
        self.assertIn('café', self.lexicon.search('caf')['words'])

    def test_anchor_probe_consumes_the_final_query_timeout(self):
        # Simulate a slow FTS probe without sleeping. The final query must
        # cancel, rather than receive another two seconds after the probe.
        clock = [0.0]
        original = self.lexicon._bounded_rows
        def slow_probe(sql, arguments, **kwargs):
            result = original(sql, arguments, **kwargs)
            clock[0] = 2.1
            return result
        with patch("sillage.lexicon.time.monotonic", side_effect=lambda: clock[0]), \
             patch("sillage.lexicon._SEARCH_STEPS", 1), \
             patch.object(self.lexicon, "_bounded_rows", side_effect=slow_probe):
            with self.assertRaisesRegex(SearchTooBroadError, "Recherche trop large"):
                self.lexicon.search("che", mode="suffix")
        self.assertEqual(self.words("café", "exact"), {"café"})

    def test_broad_anchor_keeps_full_pattern_semantics(self):
        with patch("sillage.lexicon._BROAD_MATCHES", 1):
            self.assertEqual(self.words("*che", "pattern"), {"tache", "tâche"})
            self.assertEqual(self.words("che", "suffix"), {"tache", "tâche"})
