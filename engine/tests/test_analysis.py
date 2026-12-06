"""Real embedded-engine integration tests; no pip and no network required."""
from pathlib import Path
import sys
import shutil
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from sillage import analysis


def selected(text, issue):
    raw = text.encode("utf-16-le")
    return raw[issue["start"] * 2:(issue["start"] + issue["length"]) * 2].decode("utf-16-le")


class AnalysisTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        if not analysis.engine_status()["available"]:
            raise AssertionError("Grammalecte doit être réellement embarqué pour ces tests.")

    def test_real_agreement_and_spelling_suggestions(self):
        text = "Les chat dorment. Une sourris passe."
        result = analysis.analyze(text)
        grammar = [item for item in result["issues"] if item["category"] == "grammar"]
        spelling = [item for item in result["issues"] if item["category"] == "spelling"]
        self.assertTrue(any(selected(text, item) == "chat" and "chats" in item["suggestions"] for item in grammar))
        self.assertTrue(any(selected(text, item) == "sourris" and "souris" in item["suggestions"] for item in spelling))
        self.assertTrue(all(item["source"] == "Grammalecte" for item in grammar + spelling))

    def test_utf16_after_emoji_crlf_and_combining_marks(self):
        text = "👩🏽‍💻 Café\r\n😀 Ils sont aller au marché.\r\nCafe\u0301. Les chat dorment."
        result = analysis.analyze(text)
        grammar = [item for item in result["issues"] if item["category"] == "grammar"]
        self.assertTrue(any(selected(text, item) == "aller" for item in grammar))
        self.assertTrue(any(selected(text, item) == "chat" for item in grammar))
        for item in result["issues"]:
            self.assertGreaterEqual(item["start"], 0)
            self.assertGreater(item["length"], 0)
            self.assertLessEqual(item["start"] + item["length"], len(text.encode("utf-16-le")) // 2)
            selected(text, item)  # A range must never split a surrogate pair.

    def test_ignored_words_and_rules_do_not_leak_to_next_request(self):
        text = "Les chat dorment. Une sourris passe."
        original = analysis.analyze(text)
        rule = next(item["ruleID"] for item in original["issues"] if item["category"] == "grammar")
        ignored = analysis.analyze(text, {"ignoredWords": ["SOURRIS"], "ignoredRules": [rule]})
        self.assertFalse(any(item["ruleID"] == rule or item["category"] == "spelling" for item in ignored["issues"]))
        self.assertEqual(original, analysis.analyze(text))

    def test_ignored_spelling_rule_skips_dictionary_scan_and_suggestions_only(self):
        text = "Les chat dorment. Une sourris passe."
        original = analysis.analyze(text)
        expected = {**original, "issues": [item for item in original["issues"] if item["category"] != "spelling"]}
        checker = analysis.get_engine().checker.oSpellChecker
        for rule in ("GRAMMALECTE_SPELLING", "Grammalecte:GRAMMALECTE_SPELLING"):
            with self.subTest(rule=rule), patch.object(checker, "parseParagraph", wraps=checker.parseParagraph) as scan:
                self.assertEqual(analysis.analyze(text, {"ignoredRules": [rule]}), expected)
                scan.assert_not_called()
        self.assertEqual(analysis.analyze(text), original)

    def test_repeated_misspelling_suggestions_are_shared_within_request_only(self):
        engine = analysis.get_engine()
        checker = engine.checker.oSpellChecker
        text = "Une sourris passe.\n" * 8
        with patch.object(checker, "suggest", wraps=checker.suggest) as suggest:
            first = analysis.analyze(text)
            self.assertEqual([call.args[0] for call in suggest.call_args_list], ["sourris"])
            second = analysis.analyze(text)
            self.assertEqual([call.args[0] for call in suggest.call_args_list], ["sourris", "sourris"])
        self.assertEqual(first, second)
        self.assertEqual(len([item for item in first["issues"] if item["category"] == "spelling"]), 8)

    def test_morphology_storage_is_bounded_without_changing_findings_or_options(self):
        engine = analysis.get_engine()
        checker = engine.checker.oSpellChecker
        text = "La note est validée. La lettre est envoyée. Le dossier est pris par Léa."
        expected = analysis.analyze(text)
        checker.clearStorage()
        with patch.object(analysis, "_MORPHOLOGY_CACHE_WORDS", 2):
            self.assertEqual(analysis.analyze(text), expected)
            self.assertLessEqual(len(checker._dMorphologies), 2)
            self.assertLessEqual(len(checker._dLemmas), 2)
            self.assertEqual(analysis.analyze(text), expected)
            analysis.analyze("Je vais entrainer cette équipe.", {"reform1990": True})
            self.assertEqual(analysis.analyze(text, {"reform1990": False}), expected)
        self.assertEqual(analysis.analyze(text), expected)

    def test_decomposed_accents_are_accepted_and_corrections_cover_whole_sequence(self):
        text = "😀 Le cafe\u0301 est bon. Une sourri\u0301s passe."
        result = analysis.analyze(text)
        spelling = [item for item in result["issues"] if item["category"] == "spelling"]
        self.assertFalse(any(selected(text, item).startswith("cafe") for item in spelling))
        self.assertTrue(any(selected(text, item) == "sourri\u0301s" for item in spelling))

    def test_composed_fast_path_preserves_combining_and_canonical_boundaries(self):
        for text, composed, boundaries in (
            ("😀 café", "😀 café", list(range(7))),
            ("e\u0301", "é", [0, 2]),
            ("x\u0301", "x\u0301", [0, 2, 2]),
            ("\u0915\u093e", "\u0915\u093e", [0, 2, 2]),
            ("\u212b", "Å", [0, 1]),
            ("\u1100\u1161", "\u1100\u1161", [0, 1, 2]),
            ("\u0301a", "\u0301a", [0, 1, 2]),
            ("a\u034fb", "a\u034fb", [0, 2, 2, 3]),
        ):
            with self.subTest(text=text):
                self.assertEqual(analysis._normalized_with_offsets(text), (composed, boundaries))

    def test_reform_dictionary_really_switches_and_resets(self):
        text = "Je vais entrainer cette équipe."
        classic = analysis.analyze(text, {"reform1990": False})
        reform = analysis.analyze(text, {"reform1990": True})
        self.assertTrue(any(selected(text, item) == "entrainer" and item["category"] == "spelling" for item in classic["issues"]))
        self.assertFalse(any(selected(text, item) == "entrainer" and item["category"] == "spelling" for item in reform["issues"]))
        self.assertEqual(classic, analysis.analyze(text, {"reform1990": False}))

    def test_typography_and_style_options(self):
        text = "J'aime monter en haut: c'est utile ! Dans le but de réussir, je travaille."
        enabled = analysis.analyze(text)
        self.assertTrue(any(item["category"] == "typography" for item in enabled["issues"]))
        self.assertTrue(any(item["category"] == "style" for item in enabled["issues"]))
        disabled = analysis.analyze(text, {"checkTypography": False, "checkStyle": False})
        self.assertFalse(any(item["category"] in {"style", "typography", "repetition", "inclusive"} for item in disabled["issues"]))

    def test_clean_french_does_not_produce_errors(self):
        result = analysis.analyze("Les enfants jouent dans le jardin. Ils sont heureux.")
        self.assertFalse([item for item in result["issues"] if item["severity"] == "error"])

    def test_repetitions_ranges_stopwords_and_style_toggle(self):
        text = "😀 Jardin jardin et jardin. Et le jardin est calme."
        result = analysis.analyze(text)
        self.assertEqual(len(result["repetitions"]), 1)
        repetition = result["repetitions"][0]
        self.assertEqual((repetition["word"], repetition["count"]), ("jardin", 4))
        self.assertEqual([selected(text, item).casefold() for item in repetition["ranges"]], ["jardin"] * 4)
        self.assertTrue(any(item["category"] == "repetition" for item in result["issues"]))
        disabled = analysis.analyze(text, {"checkStyle": False})
        self.assertEqual(disabled["repetitions"], result["repetitions"])
        self.assertFalse(any(item["category"] == "repetition" for item in disabled["issues"]))
        ignored = analysis.analyze(text, {"ignoredWords": ["Jardin"]})
        self.assertFalse(ignored["repetitions"])

    def test_statistics_empty_and_abbreviations(self):
        empty = analysis.analyze("")["statistics"]
        for value in empty.values():
            self.assertEqual(value, 0)
        text = "M. Dupont lit 3.14 pages. Puis il écrit.\n\nUn dernier paragraphe"
        result = analysis.analyze(text)["statistics"]
        self.assertEqual(result["sentences"], 3)
        self.assertEqual(result["paragraphs"], 2)
        self.assertEqual(result["characters"], len(text))
        self.assertLessEqual(result["uniqueWords"], result["words"])
        self.assertTrue(0 <= result["readability"] <= 100)

    def test_long_sentence_is_advisory_and_has_no_automatic_replacement(self):
        text = "La " + " et ".join(["maison"] * 38) + "."
        issues = analysis.analyze(text)["issues"]
        issue = next(item for item in issues if item["ruleID"] == "SILLAGE_LONG_SENTENCE")
        self.assertEqual(issue["severity"], "info")
        self.assertEqual(issue["suggestions"], [])

    def test_invalid_parameters_and_limits(self):
        for options in ({"language": "en"}, {"checkStyle": 1}, {"ignoredWords": "mot"}, [], {"ignoredRules": [12]}):
            with self.subTest(options=options), self.assertRaises(ValueError):
                analysis.analyze("Bonjour.", options)
        for text in (None, "\ud800", "a" * (analysis.MAX_TEXT_LENGTH + 1)):
            with self.subTest(text_type=type(text)), self.assertRaises(ValueError):
                analysis.analyze(text)

    def test_missing_engine_remains_honest_and_preserves_local_features(self):
        with tempfile.TemporaryDirectory() as directory:
            missing = analysis.GrammalecteEngine(directory)
        self.assertFalse(missing.status()["available"])
        with patch.object(analysis, "get_engine", return_value=missing):
            result = analysis.analyze("Les chat dorment: c'est certain !")
            self.assertFalse(result["engine"]["available"])
            self.assertFalse(any(item["category"] in {"grammar", "spelling"} for item in result["issues"]))
            self.assertTrue(any(item["category"] == "typography" for item in result["issues"]))
            self.assertGreater(result["statistics"]["words"], 0)
            with self.assertRaises(analysis.ConjugationError) as error:
                analysis.conjugate("aller")
            self.assertEqual(error.exception.code, "ENGINE_UNAVAILABLE")

    def test_altered_embedded_engine_is_rejected_before_import(self):
        with tempfile.TemporaryDirectory() as directory:
            destination = Path(directory) / "vendor"
            shutil.copytree(analysis.VENDOR, destination, ignore=shutil.ignore_patterns("*.zip", "__pycache__"))
            path = destination / "grammalecte/fr/gc_rules.py"
            with path.open("a") as output:
                output.write("\n# modified after download\n")
            engine = analysis.GrammalecteEngine(destination)
            self.assertFalse(engine.status()["available"])
            self.assertIn("altéré", engine.status()["message"])


class ConjugationTests(unittest.TestCase):
    def table(self, result, mood, tense):
        return next(table for table in result["tables"] if table["mood"] == mood and table["tense"] == tense)

    def test_full_regular_and_irregular_paradigms(self):
        for verb in ("manger", "finir", "être", "avoir", "aller", "prendre"):
            with self.subTest(verb=verb):
                result = analysis.conjugate(verb)
                self.assertGreaterEqual(len(result["tables"]), 22)
                self.assertEqual(len(self.table(result, "Indicatif", "Présent")["forms"]), 6)
                self.assertEqual(len(self.table(result, "Subjonctif", "Plus-que-parfait")["forms"]), 6)
                self.assertEqual(len(self.table(result, "Impératif", "Passé")["forms"]), 3)
                self.assertGreaterEqual(len(self.table(result, "Participe", "Passé")["forms"]), 1)
                self.assertLessEqual(len(self.table(result, "Participe", "Passé")["forms"]), 4)
        result = analysis.conjugate("aller")
        self.assertEqual(self.table(result, "Indicatif", "Passé composé")["forms"][-1]["form"], "sont allés")
        self.assertEqual(self.table(analysis.conjugate("avoir"), "Indicatif", "Présent")["forms"][0], {"pronoun": "j’", "form": "ai"})

    def test_pronominal_and_required_pronominal(self):
        result = analysis.conjugate("se laver")
        self.assertEqual(self.table(result, "Indicatif", "Présent")["forms"][0]["form"], "me lave")
        self.assertEqual(self.table(result, "Indicatif", "Passé composé")["forms"][0]["form"], "me suis lavé")
        self.assertEqual(analysis.conjugate("s'en aller")["verb"], "s’en aller")
        self.assertEqual(analysis.conjugate("souvenir")["verb"], "se souvenir")

    def test_defective_verbs_do_not_fabricate_forms(self):
        result = analysis.conjugate("falloir")
        self.assertEqual(self.table(result, "Indicatif", "Présent")["forms"], [{"pronoun": "il", "form": "faut"}])
        result = analysis.conjugate("gésir")
        self.assertFalse(any(table["tense"] == "Passé composé" for table in result["tables"]))
        self.assertFalse(any(form["form"].endswith(" ") for table in result["tables"] for form in table["forms"]))
        result = analysis.conjugate("s’agir")
        self.assertEqual(self.table(result, "Indicatif", "Présent")["forms"], [{"pronoun": "il", "form": "s’agit"}])
        self.assertFalse(any(table["mood"] == "Impératif" for table in result["tables"]))

    def test_unknown_verb_is_explicit(self):
        with self.assertRaises(analysis.ConjugationError) as error:
            analysis.conjugate("sillagifierxyz")
        self.assertEqual(error.exception.code, "UNKNOWN_VERB")


if __name__ == "__main__":
    unittest.main()
