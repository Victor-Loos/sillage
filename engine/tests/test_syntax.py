import json
import importlib.util
from pathlib import Path
import subprocess
import sys
import tempfile
from types import SimpleNamespace
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from sillage import syntax

prepare_spec = importlib.util.spec_from_file_location("prepare_syntax", syntax.ROOT / "tools/prepare-syntax.py")
preparation = importlib.util.module_from_spec(prepare_spec)
prepare_spec.loader.exec_module(preparation)


def source_slice(text, start, length):
    return text.encode("utf-16-le")[2 * start:2 * (start + length)].decode("utf-16-le")


class Sentence(list):
    def __init__(self, tokens, text, start, end):
        super().__init__(tokens)
        self.text, self.start_char, self.end_char = text, start, end


def token(index, text, start, *, lemma="_", pos="_", relation="dep"):
    value = SimpleNamespace(i=index, text=text, idx=start, lemma_=lemma, pos_=pos,
                            tag_=pos, dep_=relation, morph="")
    value.head = value
    return value


class SyntaxContractTests(unittest.TestCase):
    def make_model(self, directory, profile="accurate"):
        model = Path(directory) / "Syntax/models" / profile
        model.mkdir(parents=True)
        for name in ["config.cfg", "meta.json", "tokenizer"]:
            (model / name).touch()
        return model

    def test_validation_is_french_and_bounded_in_utf16(self):
        for invalid in [None, 4, [], "\ud800", "x" * 12001, "😀" * 6001]:
            with self.subTest(value=str(invalid)[:30]), self.assertRaises(syntax.SyntaxAnalysisError) as caught:
                syntax.analyze_syntax(invalid)
            self.assertEqual(caught.exception.code, "INVALID_PARAMS")
        syntax._validate_text("😀" * 6000)

    def test_absent_model_is_explicit_and_does_not_spawn(self):
        with tempfile.TemporaryDirectory() as directory, patch.object(syntax.subprocess, "Popen") as spawn:
            value = syntax.analyze_syntax("Le chat dort.", directory)
            self.assertFalse(value["available"])
            self.assertIn("absent", value["message"])
            self.assertEqual(value["sentences"], [])
            self.assertEqual(set(value), {"available", "engine", "model", "message", "sentences"})
            spawn.assert_not_called()

    def test_unknown_profile_is_invalid_and_never_spawns(self):
        for profile in ["fast", "ACCURATE", "", None, {}, 7]:
            with self.subTest(profile=profile), patch.object(syntax.subprocess, "Popen") as spawn:
                with self.assertRaises(syntax.SyntaxAnalysisError) as caught:
                    syntax.analyze_syntax("Il lit.", profile=profile)
                self.assertEqual(caught.exception.code, "INVALID_PARAMS")
                self.assertIn("accurate ou balanced", str(caught.exception))
                spawn.assert_not_called()

    def test_accurate_never_substitutes_balanced_or_legacy_or_another_install(self):
        with tempfile.TemporaryDirectory() as directory:
            self.make_model(directory, "balanced")
            (Path(directory) / "Syntax/model").mkdir()
            with patch.object(syntax.subprocess, "Popen") as spawn:
                value = syntax.analyze_syntax("Il lit.", directory)
            self.assertFalse(value["available"])
            self.assertEqual(value["model"], "fr_dep_news_trf-3.8.0")
            self.assertIn("accurate absent", value["message"])
            spawn.assert_not_called()

    def test_missing_balanced_keeps_its_own_identity(self):
        with tempfile.TemporaryDirectory() as directory:
            self.make_model(directory)
            value = syntax.analyze_syntax("Il lit.", directory, "balanced")
            self.assertFalse(value["available"])
            self.assertEqual(value["model"], "fr_core_news_md-3.8.0")
            self.assertIn("balanced absent", value["message"])

    def test_balanced_weights_at_accurate_path_are_rejected_before_loading(self):
        with tempfile.TemporaryDirectory() as directory:
            model = self.make_model(directory)
            (model / "meta.json").write_text(json.dumps({"lang": "fr", "name": "core_news_md", "version": "3.8.0"}))
            value = syntax._worker("Il lit.", model, "accurate")
            self.assertFalse(value["available"])
            self.assertEqual(value["model"], "fr_dep_news_trf-3.8.0")
            self.assertIn("profil français épinglé", value["message"])

    def test_utf16_offsets_sentence_local_heads_and_no_normalization(self):
        text = "😀 e\u0301crit. Il lit."
        emoji = token(0, "😀", 0)
        verb = token(1, "e\u0301crit", 2, lemma="écrire", pos="VERB", relation="ROOT")
        emoji.head = verb
        pronoun = token(2, "Il", 10, pos="PRON", relation="nsubj")
        second = token(3, "lit", 13, lemma="lire", pos="VERB", relation="ROOT")
        pronoun.head = second
        doc = SimpleNamespace(sents=[Sentence([emoji, verb], text[:8], 0, 8),
                                     Sentence([pronoun, second], text[10:], 10, len(text))])
        sentences = syntax._serialize_doc(doc, text)
        self.assertEqual(sentences[0]["tokens"][0]["length"], 2)
        self.assertEqual(sentences[0]["tokens"][1]["start"], 3)
        self.assertEqual(sentences[1]["tokens"][0]["id"], 1)
        self.assertEqual(sentences[1]["tokens"][0]["head"], 2)
        self.assertEqual(sentences[1]["tokens"][1]["head"], 0)
        for sentence in sentences:
            self.assertEqual(source_slice(text, sentence["start"], sentence["length"]), sentence["text"])
            for value in sentence["tokens"]:
                self.assertEqual(source_slice(text, value["start"], value["length"]), value["form"])

    def test_unaligned_expanded_contraction_has_null_ranges(self):
        first, second = token(0, "à", 0), token(1, "le", 0)
        first.head = second
        result = syntax._serialize_doc(SimpleNamespace(sents=[Sentence([first, second], "au", 0, 2)]), "au")
        self.assertTrue(all(t["start"] is None and t["length"] is None for t in result[0]["tokens"]))

    def test_heads_cannot_escape_the_sentence(self):
        value = token(0, "chat", 0)
        value.head = token(2, "dort", 5)
        with self.assertRaises(ValueError):
            syntax._serialize_doc(SimpleNamespace(sents=[Sentence([value], "chat", 0, 4)]), "chat")

    def test_worker_timeout_kills_and_reaps_and_releases_lock(self):
        for profile, timeout in [("accurate", 120), ("balanced", 45)]:
            with self.subTest(profile=profile), tempfile.TemporaryDirectory() as directory:
                self.make_model(directory, profile)
                with patch.object(syntax.subprocess, "Popen") as spawn:
                    child = spawn.return_value
                    child.communicate.side_effect = subprocess.TimeoutExpired("syntax", timeout)
                    child.poll.return_value = None
                    value = syntax.analyze_syntax("Bonjour.", directory, profile)
                    self.assertFalse(value["available"])
                    self.assertIn(f"{timeout} secondes", value["message"])
                    self.assertEqual(child.communicate.call_args.kwargs["timeout"], timeout)
                    child.kill.assert_called_once()
                    child.wait.assert_called_once()
                    self.assertFalse(syntax._ANALYSIS_LOCK.locked())

    def test_cancellation_kills_reaps_closes_pipes_and_releases_lock(self):
        with tempfile.TemporaryDirectory() as directory:
            self.make_model(directory)
            with patch.object(syntax.subprocess, "Popen") as spawn:
                child = spawn.return_value
                child.communicate.side_effect = KeyboardInterrupt
                child.poll.return_value = None
                with self.assertRaises(KeyboardInterrupt):
                    syntax.analyze_syntax("Il lit.", directory)
                child.kill.assert_called_once()
                child.wait.assert_called_once()
                for pipe in [child.stdin, child.stdout, child.stderr]:
                    pipe.close.assert_called_once()
                self.assertFalse(syntax._ANALYSIS_LOCK.locked())

    def test_worker_cannot_return_a_different_profile(self):
        with tempfile.TemporaryDirectory() as directory:
            self.make_model(directory)
            with patch.object(syntax.subprocess, "Popen") as spawn:
                child = spawn.return_value
                child.returncode = 0
                child.communicate.return_value = (json.dumps(syntax._result(available=True, profile="balanced")), "")
                self.assertFalse(syntax.analyze_syntax("Il lit.", directory)["available"])

    def test_audit_forbids_dns_tcp_and_udp(self):
        for event, args in [("socket.connect", ()), ("socket.getaddrinfo", ()),
                            ("socket.sendto", ()), ("socket.__new__", (None, 2, 1, 0)),
                            ("socket.__new__", (None, 10, 2, 0)), ("urllib.Request", ())]:
            with self.subTest(event=event), self.assertRaises(OSError):
                syntax._prohibit_network(event, args)

    def test_runtime_is_explicitly_offline_and_thread_bounded(self):
        environment = syntax._offline_environment()
        self.assertEqual(environment["HF_HUB_OFFLINE"], "1")
        self.assertEqual(environment["TRANSFORMERS_OFFLINE"], "1")
        self.assertEqual(environment["OPENBLAS_NUM_THREADS"], "1")
        self.assertNotIn("PYTHONPATH", environment)


class PreparationTests(unittest.TestCase):
    def test_runtime_failure_restores_old_files_and_receipt(self):
        with tempfile.TemporaryDirectory() as directory:
            site, target = Path(directory) / "site", Path(directory) / "target"
            site.mkdir()
            target.mkdir()
            (site / "shared.py").write_text("old")
            (site / "unrelated.py").write_text("preserved")
            (site / "sillage-syntax-receipt.json").write_text("old receipt")
            (target / "shared.py").write_text("new")
            (target / "torch.py").write_text("new dependency")
            previous = {"files": {"shared.py": "old hash"}}
            receipt = {"files": {n: preparation.digest(target / n) for n in ["shared.py", "torch.py"]}}
            with patch.object(preparation, "verify_files", side_effect=OSError("simulated publication failure")):
                with self.assertRaises(OSError):
                    preparation.install_runtime(target, site, previous, receipt)
            self.assertEqual((site / "shared.py").read_text(), "old")
            self.assertEqual((site / "unrelated.py").read_text(), "preserved")
            self.assertEqual((site / "sillage-syntax-receipt.json").read_text(), "old receipt")
            self.assertFalse((site / "torch.py").exists())

    def test_legacy_receipt_is_read_without_rewriting_and_files_are_safe(self):
        with tempfile.TemporaryDirectory() as directory:
            site = Path(directory)
            receipt = {"profile": "linux-x86_64", "python": "3.12", "wheels": {}, "files": {"spacy/__init__.py": "hash"}}
            path = site / "sillage-syntax-receipt.json"
            content = json.dumps(receipt)
            path.write_text(content)
            self.assertEqual(preparation.read_receipt(site, "linux-x86_64")["analysisProfiles"], ["balanced"])
            self.assertEqual(path.read_text(), content)
            receipt["files"] = {"../outside": "hash"}
            path.write_text(json.dumps(receipt))
            with self.assertRaises(ValueError):
                preparation.read_receipt(site, "linux-x86_64")

    def test_intel_accurate_fails_before_any_download(self):
        manifest = json.loads(preparation.MANIFEST.read_text())
        with patch.object(preparation, "fetch") as fetch:
            with self.assertRaisesRegex(ValueError, "Torch 2.6.0"):
                preparation.prepare(manifest, "x86_64", Path("unused"), False, "accurate")
            fetch.assert_not_called()
        self.assertEqual(len(preparation.runtime_wheels(manifest, "macos-x86_64", ["balanced"])), 42)

    def test_preparing_balanced_retains_accurate_runtime_additions(self):
        manifest = json.loads(preparation.MANIFEST.read_text())
        wheels = preparation.runtime_wheels(manifest, "linux-x86_64", ["accurate", "balanced"])
        self.assertEqual(len(wheels), 54)
        torch = next(w for w in wheels if w["name"] == "torch")
        self.assertEqual(torch["version"], "2.6.0+cpu")
        self.assertIn("/whl/cpu/", torch["url"])
        self.assertFalse(any(w["name"].startswith("nvidia-") for w in wheels))


REAL_TEXT = ("Le chat mange une souris. 😀 L’e\u0301le\u0300ve va au parc du village. "
             "Les lettres que Marie écrit sont longues. "
             "La décision que le maire a prise surprend les habitants. "
             "Bien qu’il pleuve, nous sortirons quand tu arriveras. "
             "Elle lui demande de partir sans faire de bruit. "
             "Les enfants ont été récompensés par leur professeur.")
REAL_RESULTS = {}


def prepared_result(profile):
    if not (syntax._model_path(profile=profile) / "config.cfg").is_file():
        raise unittest.SkipTest(f"Modèle réel non préparé : python3 tools/prepare-syntax.py --profile {profile} --smoke")
    if profile not in REAL_RESULTS:
        # Empty caches prove that the serialized model is sufficient. The real
        # worker also installs its network audit hook before importing Torch.
        with tempfile.TemporaryDirectory() as directory, patch.dict("os.environ", {"HF_HOME": directory, "TORCH_HOME": directory}):
            value = syntax.analyze_syntax(REAL_TEXT, profile=profile)
        if not value["available"]:
            raise AssertionError(value["message"])
        REAL_RESULTS[profile] = value
    return REAL_RESULTS[profile]


class PreparedParserTests(unittest.TestCase):
    PROFILE = "balanced"

    @classmethod
    def setUpClass(cls):
        cls.text = REAL_TEXT
        cls.value = prepared_result(cls.PROFILE)

    def test_actual_trained_dependencies_lemmas_and_morphology(self):
        first = self.value["sentences"][0]
        tokens = {t["form"]: t for t in first["tokens"]}
        self.assertEqual(tokens["mange"]["lemma"], "manger")
        self.assertEqual(tokens["mange"]["upos"], "VERB")
        self.assertEqual(tokens["mange"]["head"], 0)
        self.assertEqual(tokens["mange"]["relation"], "root")
        self.assertEqual(tokens["chat"]["relation"], "nsubj")
        self.assertEqual(tokens["chat"]["head"], tokens["mange"]["id"])
        self.assertEqual(tokens["souris"]["relation"], "obj")
        self.assertIn("Tense=Pres", tokens["mange"]["features"])

    def test_actual_unicode_contractions_and_dependency_trees(self):
        forms = []
        for index, sentence in enumerate(self.value["sentences"]):
            self.assertEqual(sentence["id"], index)
            self.assertEqual(source_slice(self.text, sentence["start"], sentence["length"]), sentence["text"])
            tokens = sentence["tokens"]
            self.assertEqual([t["id"] for t in tokens], list(range(1, len(tokens) + 1)))
            self.assertEqual(sum(t["head"] == 0 for t in tokens), 1)
            for value in tokens:
                forms.append(value["form"])
                self.assertEqual(source_slice(self.text, value["start"], value["length"]), value["form"])
                visited, current = set(), value["id"]
                while current:
                    self.assertNotIn(current, visited)
                    visited.add(current)
                    self.assertTrue(1 <= current <= len(tokens))
                    current = tokens[current - 1]["head"]
        self.assertIn("😀", forms)
        self.assertTrue(any("\u0301" in form for form in forms))
        self.assertIn("au", forms)
        self.assertIn("du", forms)
        self.assertEqual(json.loads(json.dumps(self.value, ensure_ascii=False)), self.value)


class AccuratePreparedParserTests(PreparedParserTests):
    PROFILE = "accurate"

    def test_actual_accurate_tree_comparison_on_french_clauses(self):
        balanced = prepared_result("balanced")

        def edge(result, beginning, form):
            sentence = next(s for s in result["sentences"] if s["text"].startswith(beginning))
            value = next(t for t in sentence["tokens"] if t["form"] == form)
            return (value["relation"], sentence["tokens"][value["head"] - 1]["form"] if value["head"] else "ROOT")

        expected = [("La décision", "prise", ("acl:relcl", "décision")),
                    ("La décision", "surprend", ("root", "ROOT")),
                    ("Bien qu’il", "il", ("expl:subj", "pleuve")),
                    ("Bien qu’il", "pleuve", ("advcl", "sortirons")),
                    ("Elle lui", "faire", ("advcl", "partir")),
                    ("Les enfants", "enfants", ("nsubj:pass", "récompensés")),
                    ("Les enfants", "professeur", ("obl:agent", "récompensés"))]
        differences = []
        for beginning, form, gold in expected:
            with self.subTest(clause=beginning, form=form):
                accurate_edge = edge(self.value, beginning, form)
                self.assertEqual(accurate_edge, gold)
                if edge(balanced, beginning, form) != accurate_edge:
                    differences.append(form)
        # A targeted regression sample, not a claim of a benchmark score.
        self.assertIn("prise", differences)
        self.assertIn("il", differences)
        self.assertIn("faire", differences)
        self.assertEqual(self.value["model"], "fr_dep_news_trf-3.8.0")
        self.assertEqual(balanced["model"], "fr_core_news_md-3.8.0")


if __name__ == "__main__":
    unittest.main()
