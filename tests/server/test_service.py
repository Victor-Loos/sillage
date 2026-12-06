"""Service invariants, including real French detection and concurrent requests."""
from concurrent.futures import ThreadPoolExecutor
import contextlib
import gzip
import hashlib
import importlib.util
import io
import json
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[2]
sys.path[:0] = [str(ROOT / "engine"), str(ROOT / "apps/server")]
from sillage_server.service import ServiceError, SillageService
from sillage import analysis


def revision(text):
    return hashlib.sha256(text.encode()).hexdigest()


def fake_result(issues):
    return {"issues": issues, "statistics": {}, "repetitions": [], "engine": {"available": True}}


def fake_issue(identifier, start, length, replacement="x", rule="TEST"):
    return {"id": identifier, "ruleID": rule, "category": "grammar", "severity": "error",
            "start": start, "length": length, "message": "Test", "suggestions": [replacement], "source": "Test"}


class ServiceTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.temp = tempfile.TemporaryDirectory()
        cls.service = SillageService(cls.temp.name)

    @classmethod
    def tearDownClass(cls):
        cls.temp.cleanup()

    def assertError(self, code, action):
        with self.assertRaises(ServiceError) as raised:
            action()
        self.assertEqual(raised.exception.code, code)
        return raised.exception

    def test_real_agreement_context_and_utf16(self):
        text = "👩🏽‍💻 Cafe\u0301. Les chat dorment."
        result = self.service.analyze_text(text)
        issue = next(i for i in result["issues"] if i["original"] == "chat")
        self.assertIn("chats", issue["suggestions"])
        self.assertEqual(text.encode("utf-16-le")[issue["start"] * 2:(issue["start"] + issue["length"]) * 2].decode("utf-16-le"), "chat")
        self.assertEqual(result["revision"], revision(text))
        self.assertEqual(result["offsetEncoding"], "utf-16")
        self.assertTrue(issue["contextBefore"].endswith("Les "))
        self.assertEqual(result["summary"]["total"], len(result["issues"]))

    def test_apply_real_correction_preserves_decomposed_accents_and_emoji(self):
        text = "😀 Cafe\u0301. Les chat dorment."
        result = self.service.analyze_text(text)
        issue = next(i for i in result["issues"] if i["original"] == "chat")
        applied = self.service.apply_corrections(text, result["revision"], [{"issueID": issue["id"], "replacement": "chats"}])
        self.assertEqual(applied["text"], "😀 Cafe\u0301. Les chats dorment.")
        self.assertEqual(applied["revision"], applied["analysis"]["revision"])
        self.assertEqual(applied["applied"][0]["original"], "chat")
        self.assertNotIn(issue["ruleID"], [i["ruleID"] for i in applied["analysis"]["issues"]])

    def test_stale_revision_and_unknown_issue(self):
        text = "Les chat dorment."
        result = self.service.analyze_text(text)
        error = self.assertError("STALE_REVISION", lambda: self.service.apply_corrections(text + "!", result["revision"], []))
        self.assertEqual(error.status_code, 409)
        self.assertError("UNKNOWN_ISSUE", lambda: self.service.apply_corrections(text, result["revision"], [{"issueID": "missing", "replacement": "chats"}]))

    def test_unoffered_and_duplicate_corrections_are_rejected(self):
        text = "Les chat dorment."
        result = self.service.analyze_text(text)
        issue = next(i for i in result["issues"] if i["original"] == "chat")
        chosen = {"issueID": issue["id"], "replacement": "chats"}
        self.assertError("INVALID_SUGGESTION", lambda: self.service.apply_corrections(text, result["revision"], [{**chosen, "replacement": "chiens"}]))
        self.assertError("DUPLICATE_CORRECTION", lambda: self.service.apply_corrections(text, result["revision"], [chosen, chosen]))

    def test_overlap_rejected_atomically(self):
        issues = [fake_issue("a", 0, 2), fake_issue("b", 1, 2)]
        with patch.object(analysis, "analyze", return_value=fake_result(issues)):
            self.assertError("OVERLAPPING_CORRECTIONS", lambda: self.service.apply_corrections("abcd", revision("abcd"), [
                {"issueID": "a", "replacement": "x"}, {"issueID": "b", "replacement": "x"}]))

    def test_surrogate_split_rejected_in_engine_output(self):
        with patch.object(analysis, "analyze", return_value=fake_result([fake_issue("a", 1, 1)])):
            self.assertError("INVALID_ENGINE_RANGE", lambda: self.service.analyze_text("😀"))

    def test_adjacent_non_overlapping_changes_apply_right_to_left(self):
        issues = [fake_issue("a", 0, 1, "long"), fake_issue("b", 1, 1, "z")]
        with patch.object(analysis, "analyze", side_effect=[fake_result(issues), fake_result([])]):
            updated = self.service.apply_corrections("ab", revision("ab"), [{"issueID": "a", "replacement": "long"}, {"issueID": "b", "replacement": "z"}])
        self.assertEqual(updated["text"], "longz")

    def test_auto_correction_requires_rules_and_only_uses_allowlist(self):
        text = "Les chat dorment. Une sourris passe."
        result = self.service.analyze_text(text)
        rule = next(i["ruleID"] for i in result["issues"] if i["original"] == "chat")
        self.assertError("RULES_REQUIRED", lambda: self.service.correct_text(text))
        update = self.service.correct_text(text, rule_ids=[rule])
        self.assertEqual(update["text"], "Les chats dorment. Une sourris passe.")
        self.assertEqual(update["passes"], 1)
        self.assertTrue(all(i["ruleID"] == rule for i in update["applied"]))
        self.assertEqual(update["applied"][0]["sourceRevision"], revision(text))
        self.assertEqual(self.service.correct_text(text, rule_ids=["NO_SUCH_RULE"])["text"], text)

    def test_auto_ambiguous_suggestions_are_not_applied(self):
        text = "Ils sont aller au marché."
        result = self.service.analyze_text(text)
        issue = next(i for i in result["issues"] if i["original"] == "aller")
        self.assertGreater(len(issue["suggestions"]), 1)
        self.assertEqual(self.service.correct_text(text, rule_ids=[issue["ruleID"]])["text"], text)

    def test_auto_pass_limit_and_cycles(self):
        first = fake_result([fake_issue("a", 0, 1, "b")])
        second = fake_result([fake_issue("b", 0, 1, "a")])
        with patch.object(analysis, "analyze", side_effect=[first, second, first]):
            result = self.service.correct_text("a", rule_ids=["TEST"], max_passes=3)
        self.assertEqual(result["text"], "b")
        self.assertEqual(result["passes"], 1)
        for bad in (0, 4, True, 1.5):
            self.assertError("INVALID_PARAMS", lambda: self.service.correct_text("a", rule_ids=["TEST"], max_passes=bad))

    def test_options_and_word_ignores_do_not_leak_between_concurrent_requests(self):
        text = "Les chat dorment. Une sourris passe."
        normal = self.service.analyze_text(text)
        rule = next(i["ruleID"] for i in normal["issues"] if i["original"] == "chat")
        def run(index):
            ignored = index % 2 == 1
            options = {"reform1990": ignored, "ignoredWords": ["sourris"] if ignored else [], "ignoredRules": [rule] if ignored else []}
            result = self.service.analyze_text(text, options)
            originals = [i["original"] for i in result["issues"]]
            return ignored, originals
        with ThreadPoolExecutor(max_workers=6) as pool:
            for ignored, originals in pool.map(run, range(24)):
                if ignored:
                    self.assertNotIn("chat", originals)
                    self.assertNotIn("sourris", originals)
                else:
                    self.assertIn("chat", originals)
                    self.assertIn("sourris", originals)
        self.assertEqual(normal, self.service.analyze_text(text))

    def test_strict_validation(self):
        for text in (None, 42, "\ud800", "bad\x00text", "a" * 200001):
            self.assertError("INVALID_PARAMS", lambda: self.service.analyze_text(text))
        for options in ([], {"language": "en"}, {"checkStyle": "false"}, {"oops": True}, {"ignoredWords": [3]}, {"ignoredRules": ["x"] * 1001}):
            self.assertError("INVALID_PARAMS", lambda: self.service.analyze_text("Bonjour.", options))
        self.assertError("INVALID_PARAMS", lambda: self.service.search_words("chat", limit=True))
        self.assertError("INVALID_PARAMS", lambda: self.service.search_words("chat", mode="sql"))
        self.assertError("INVALID_PARAMS", lambda: self.service.lookup_word(" "))

    def test_no_lexicon_is_honestly_reported_and_conjugation_still_works(self):
        self.assertEqual(self.service.lookup_word("chat")["entries"], [])
        state = self.service.status()
        self.assertFalse(state["lexicon"]["available"])
        self.assertEqual(state["lexicon"]["entries"], 0)
        self.assertNotIn("path", state["lexicon"])
        result = self.service.conjugate_verb("manger")
        self.assertTrue(result["tables"])
        self.assertEqual(result["verb"], "manger")

    def test_guides_are_real_and_have_no_shared_mutable_state(self):
        result = self.service.get_guides("accords")
        self.assertTrue(result["articles"])
        title = result["articles"][0]["title"]
        result["articles"][0]["title"] = "changed"
        self.assertEqual(self.service.get_guides("accords")["articles"][0]["title"], title)


class LexicalConcurrencyTests(unittest.TestCase):
    def test_real_sqlite_connection_is_created_in_each_calling_thread(self):
        spec = importlib.util.spec_from_file_location("service_prepare_lexicon", ROOT / "tools/prepare-lexicon.py")
        importer = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(importer)
        with tempfile.TemporaryDirectory() as directory:
            source = Path(directory) / "fixture.jsonl.gz"
            with gzip.open(source, "wt", encoding="utf-8") as output:
                output.write(json.dumps({"word": "café", "lang_code": "fr", "pos": "noun", "senses": [{"glosses": ["Une boisson."]}]}))
            with contextlib.redirect_stderr(io.StringIO()):
                importer.import_corpus(source, Path(directory) / "lexicon.sqlite3", progress_every=0)
            service = SillageService(directory)
            with ThreadPoolExecutor(max_workers=5) as pool:
                results = list(pool.map(lambda _: service.lookup_word("café"), range(12)))
            self.assertTrue(all(r["entries"][0]["word"] == "café" for r in results))
            self.assertTrue(all(r["entries"][0]["license"] == "CC BY-SA 4.0" for r in results))
            self.assertTrue(all("wiktionary.org" in r["entries"][0]["sourceURL"] for r in results))
