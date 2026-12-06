"""Evidence validation and real local subprocess/HTTP structured review transport."""
import json
import os
from pathlib import Path
import sys
import tempfile
import unicodedata
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from sillage.semantic_review import parse_review, review_text, SYSTEM_PROMPT
from sillage.rewrite import LocalRewriter, RewriteError


def observation(quote, **changes):
    value = {"kind": "reference", "quote": quote, "relatedQuotes": [],
             "explanation": "Le référent du pronom peut demander une précision.",
             "question": "À qui ce pronom renvoie-t-il ?"}
    value.update(changes)
    return value


def response(*items):
    return json.dumps({"observations": list(items)}, ensure_ascii=False)


class ReviewEvidenceTests(unittest.TestCase):
    def test_utf16_nfd_quotes_use_unchanged_source_and_related_evidence(self):
        text = "😀 Ele\u0300ve : elle lit. Marie ne répond pas."
        result = parse_review(response(observation("Élève : elle lit.", relatedQuotes=["Marie ne répond pas."])), text, "local.gguf")
        # Capital É must correspond to the real source; do not correct its spelling.
        self.assertEqual(result["observations"], [])
        result = parse_review(response(observation("Elève : elle lit.", relatedQuotes=["Marie ne répond pas."])), text, "local.gguf")
        item = result["observations"][0]
        self.assertEqual(item["start"], 3)
        self.assertEqual(item["quote"], "Ele\u0300ve : elle lit.")
        encoded = text.encode("utf-16-le")
        for proof in [item, *item["related"]]:
            actual = encoded[proof["start"] * 2:(proof["start"] + proof["length"]) * 2].decode("utf-16-le")
            self.assertEqual(actual, proof["quote"])
        self.assertTrue(result["local"])
        self.assertEqual(item["level"], "candidate")

    def test_absent_ambiguous_or_invented_secondary_quotes_are_excluded(self):
        text = "Elle lit. Elle lit. Une autre phrase."
        result = parse_review(response(observation("Elle lit."), observation("Texte inventé."),
                                       observation("Une autre phrase.", relatedQuotes=["Absent"])), text, "local")
        self.assertEqual(result["observations"], [])
        self.assertIn("3 observation", result["limitations"][-1])

    def test_partial_normalized_combining_clusters_never_expand_the_quote(self):
        for source, partial in [("e\u0301\u0327", "é"), ("e\u0301\u0301", "é"),
                                ("é\u0301", "é"), ("e\u0301\u0327", "\u0327")]:
            with self.subTest(source=repr(source), partial=repr(partial)):
                result = parse_review(response(observation(partial)), source, "local")
                self.assertEqual(result["observations"], [])
                self.assertIn("1 observation", result["limitations"][-1])
                # A canonically equivalent quotation of the entire cluster
                # remains valid and returns the exact original UTF-16 units.
                complete = unicodedata.normalize("NFC", source)
                item = parse_review(response(observation(complete)), source, "local")["observations"][0]
                self.assertEqual(item["quote"], source)
                self.assertEqual(item["length"], len(source.encode("utf-16-le")) // 2)

    def test_related_evidence_cannot_repeat_the_anchor_or_another_related_quote(self):
        source = "Elle lit. Marie écrit."
        for quotes in [["Elle lit."], ["Marie écrit.", "Marie écrit."]]:
            with self.subTest(quotes=quotes):
                result = parse_review(response(observation("Elle lit.", relatedQuotes=quotes)), source, "local")
                self.assertEqual(result["observations"], [])
                self.assertIn("1 observation", result["limitations"][-1])

    def test_canonical_and_overlapping_duplicates_are_ambiguous(self):
        for source, quote in [("é e\u0301", "é"), ("aaa", "aa")]:
            with self.subTest(source=source):
                self.assertEqual(parse_review(response(observation(quote)), source, "local")["observations"], [])

    def test_invalid_items_do_not_become_certainties_and_duplicates_are_removed(self):
        text = "Le résultat reste probable."
        item = observation(text, kind="certainty")
        result = parse_review(response(item, item, observation(text, kind="verified-fact")), text, "local")
        self.assertEqual(len(result["observations"]), 1)
        self.assertIn("1 observation", result["limitations"][-1])
        self.assertEqual(result["observations"][0]["level"], "candidate")

    def test_envelope_duplicates_constants_oversized_and_truncated_json_are_rejected(self):
        for content in ['{"observations":[],"observations":[]}', '{"observations":NaN}',
                        '{"observations":[]', '[]', response(*([observation("x")] * 13)), "x" * 65_537,
                        '{"observations":[],"text":"rewritten"}']:
            with self.subTest(content=content[:60]), self.assertRaises(RewriteError) as error:
                parse_review(content, "Texte", "local")
            self.assertEqual(error.exception.code, "REVIEW_INVALID_RESPONSE")
        self.assertEqual(parse_review(response(), "Texte", "local")["observations"], [])

    def test_invalid_input_is_rejected_before_runtime_or_model_access(self):
        class NoRuntime:
            def _runtime(self):
                raise AssertionError("Must not load any runtime")
        for text in ("", "  ", None, "x" * 12_001, "\ud800"):
            with self.subTest(text=repr(text)[:30]), self.assertRaises(RewriteError):
                review_text(NoRuntime(), text)


class ReviewTransportTests(unittest.TestCase):
    def test_failed_reviews_reap_runtime_release_lock_and_allow_rewrite_afterward(self):
        from test_rewrite import FIXTURE
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            model = root / "local.gguf"; model.write_bytes(b"GGUFfixture")
            runtime = root / "llama-server"; runtime.write_text(f"#!{sys.executable}\n" + FIXTURE); runtime.chmod(0o755)
            capture, pid = root / "request.json", root / "pid"
            text = "Le résultat reste probable."
            rewriter = LocalRewriter(runtime_path=str(runtime), model_path=str(model), timeout=0.7)
            env = {"SILLAGE_TEST_PID": str(pid), "SILLAGE_TEST_CAPTURE": str(capture), "SILLAGE_TEST_TEXT": text}
            with patch.dict(os.environ, env):
                for behavior, output, code in [("ok", '{"observations":', "REVIEW_INVALID_RESPONSE"),
                                               ("truncated", response(), "OUTPUT_TRUNCATED"),
                                               ("generate_timeout", response(), "REWRITE_TIMEOUT")]:
                    with self.subTest(behavior=behavior), patch.dict(os.environ, {
                        "SILLAGE_TEST_BEHAVIOR": behavior, "SILLAGE_TEST_OUTPUT": output,
                    }):
                        with self.assertRaises(RewriteError) as error:
                            review_text(rewriter, text)
                        self.assertEqual(error.exception.code, code)
                        self.assertFalse(rewriter._lock.locked())
                        with self.assertRaises(ProcessLookupError):
                            os.kill(int(pid.read_text()), 0)
                with patch.dict(os.environ, {"SILLAGE_TEST_BEHAVIOR": "ok", "SILLAGE_TEST_OUTPUT": text}):
                    rewritten = rewriter.rewrite(text, "polish")
                self.assertEqual(rewritten["text"], text)
                self.assertNotIn("response_format", json.loads(capture.read_text())["payload"])
                with self.assertRaises(ProcessLookupError):
                    os.kill(int(pid.read_text()), 0)

    def test_real_loopback_schema_request_and_runtime_reaped(self):
        from test_rewrite import FIXTURE
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            model = root / "local.gguf"; model.write_bytes(b"GGUFfixture")
            runtime = root / "llama-server"; runtime.write_text(f"#!{sys.executable}\n" + FIXTURE); runtime.chmod(0o755)
            capture, pid = root / "request.json", root / "pid"
            text = "Le résultat reste probable."
            env = {"SILLAGE_TEST_PID": str(pid), "SILLAGE_TEST_CAPTURE": str(capture),
                   "SILLAGE_TEST_TEXT": text, "SILLAGE_TEST_OUTPUT": response(observation(text, kind="certainty")),
                   "SILLAGE_TEST_BEHAVIOR": "ok"}
            with patch.dict(os.environ, env):
                result = review_text(LocalRewriter(runtime_path=str(runtime), model_path=str(model), timeout=4), text)
            self.assertEqual(len(result["observations"]), 1)
            payload = json.loads(capture.read_text())["payload"]
            self.assertEqual(payload["response_format"]["type"], "json_object")
            self.assertEqual(payload["response_format"]["schema"]["properties"]["observations"]["maxItems"], 12)
            self.assertEqual(payload["messages"][0]["content"], SYSTEM_PROMPT)
            self.assertEqual(payload["messages"][1]["content"], text)
            with self.assertRaises(ProcessLookupError):
                os.kill(int(pid.read_text()), 0)
