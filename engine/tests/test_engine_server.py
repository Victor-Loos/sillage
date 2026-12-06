from contextlib import redirect_stderr
import importlib.util
import io
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from types import SimpleNamespace
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from sillage import server

ROOT = Path(__file__).resolve().parents[2]


class ProtocolTests(unittest.TestCase):
    def setUp(self):
        self.directory = tempfile.TemporaryDirectory()
        self.engine = server.EngineServer(self.directory.name)

    def tearDown(self):
        self.engine.close()
        self.directory.cleanup()

    def request(self, operation, params=None):
        return self.engine.handle({"id": "test-id", "op": operation, "params": params or {}})

    def test_malformed_json_unicode_constants_and_duplicate_keys(self):
        for line in ("{", "[]", "null", "42", '{"id":"x","op":"status","params":NaN}',
                     '{"id":"x","id":"y","op":"status"}', b"\xff", '"\\ud800"',
                     '{"id":"\\ud800","op":"status"}'):
            with self.subTest(line=repr(line)):
                self.assertIn("error", server.process_line(self.engine, line))
        result = self.request("status")
        self.assertEqual(result["id"], "test-id")
        self.assertTrue(result["result"]["engine"]["available"])

    def test_parameter_validation_and_unknown_operation(self):
        for op, params in (("analyze", {}), ("analyze", {"text": 42}),
                           ("search", {"query": "a", "limit": True}),
                           ("search", {"query": "a", "mode": "sql"}),
                           ("guides", {"query": ["accord"]}), ("conjugate", {"verb": ""}),
                           ("rewrite", {"text": "Bonjour", "mode": "cloud"})):
            with self.subTest(op=op, params=params):
                self.assertIn("error", self.request(op, params))
        self.assertEqual(self.request("missing")["error"]["code"], "UNKNOWN_OPERATION")

    def test_one_response_per_line_and_recovery_after_oversized_line(self):
        valid = json.dumps({"id": "after", "op": "search", "params": {"query": "a"}}).encode() + b"\n"
        input_stream = io.BytesIO(b"{bad}\n" + b"x" * (server.MAX_REQUEST_BYTES + 200) + b"\n" + valid)
        output = io.StringIO()
        server.serve(self.engine, input_stream, output)
        rows = [json.loads(line) for line in output.getvalue().splitlines()]
        self.assertEqual(len(rows), 3)
        self.assertEqual(rows[0]["error"]["code"], "INVALID_JSON")
        self.assertEqual(rows[1]["error"]["code"], "REQUEST_TOO_LARGE")
        self.assertEqual(rows[2]["id"], "after")
        self.assertEqual(rows[2]["result"]["words"], [])

    def test_invalid_runtime_selection_never_starts_inference(self):
        for operation in ('rewrite', 'review'):
            for runtime in (42, [], '', ' ', '\x00', '\ud800', 'x' * 4097):
                with self.subTest(operation=operation, runtime=repr(runtime)), \
                        patch.object(self.engine.rewriter, '_generate') as generate:
                    response = self.request(operation, {'text': 'Texte.', 'mode': 'clarity', 'runtimePath': runtime})
                    self.assertEqual(response['error']['code'], 'INVALID_PARAMS')
                    generate.assert_not_called()

    def test_request_byte_limit_is_exclusive_and_recovers_at_the_boundary(self):
        valid = json.dumps({"id": "after", "op": "search", "params": {"query": "a"}}).encode()
        for padding in (b" ", "é".encode()):
            # Measure encoded bytes, including for the direct --request path.
            boundary = valid + padding * ((server.MAX_REQUEST_BYTES - len(valid)) // len(padding))
            boundary += b" " * (server.MAX_REQUEST_BYTES - len(boundary))
            with self.subTest(padding=padding):
                self.assertEqual(server.process_line(self.engine, boundary)["error"]["code"], "REQUEST_TOO_LARGE")
        boundary = valid + b" " * (server.MAX_REQUEST_BYTES - len(valid)) + b"\n"
        accepted = valid + b" " * (server.MAX_REQUEST_BYTES - len(valid) - 1)
        output = io.StringIO()
        server.serve(self.engine, io.BytesIO(boundary + accepted + b"\n" + valid + b"\n"), output)
        rows = [json.loads(line) for line in output.getvalue().splitlines()]
        self.assertEqual(rows[0]["error"]["code"], "REQUEST_TOO_LARGE")
        self.assertEqual(rows[1]["id"], "after")
        self.assertIn("result", rows[1])
        self.assertIn("result", rows[2])
        self.assertIn("result", server.process_line(self.engine, accepted))

    def test_optional_modules_missing_has_clean_fallback(self):
        with patch.object(server.importlib, "import_module", side_effect=ModuleNotFoundError("absent", name="sillage.lexicon")):
            result = self.request("lookup", {"word": "bonjour"})["result"]
        self.assertEqual(result["entries"], [])
        self.assertEqual(result["totalEntries"], 0)
        self.assertIn("absent", result["source"])
        self.engine._guides_loaded = False
        with patch.object(server.importlib, "import_module", side_effect=ModuleNotFoundError("absent", name="sillage.guides")):
            self.assertEqual(self.request("guides")["result"], {"articles": []})

    def test_lexicon_prints_do_not_pollute_protocol(self):
        class Noisy(server.EmptyLexicon):
            def lookup(self, word):
                print("unexpected library output")
                return super().lookup(word)
        self.engine.lexicon = Noisy(Path(self.directory.name), "test")
        errors = io.StringIO()
        with redirect_stderr(errors):
            output = io.StringIO()
            server.serve(self.engine, io.BytesIO(b'{"id":"1","op":"lookup","params":{"word":"a"}}\n'), output)
        self.assertEqual(len(output.getvalue().splitlines()), 1)
        self.assertIn("result", json.loads(output.getvalue()))
        self.assertIn("unexpected library output", errors.getvalue())

    def test_large_analysis_response_is_actionable_and_service_recovers(self):
        # A valid 200,000-character document can produce over 20 MiB of
        # advisory repetitions. The default Swift transport accepts 16 MiB.
        missing = SimpleNamespace(checker=None, findings=lambda *_: ([], []),
                                  status=lambda: {'name': 'Grammalecte', 'version': '2.3.0', 'available': False})
        requests = [
            {'id': 'large', 'op': 'analyze', 'params': {'text': 'mot ' * 50_000}},
            {'id': 'after', 'op': 'search', 'params': {'query': 'a'}},
        ]
        output = io.StringIO()
        with patch.object(server.analysis, 'get_engine', return_value=missing):
            server.serve(self.engine, io.BytesIO(('\n'.join(json.dumps(r) for r in requests) + '\n').encode()), output)
        self.assertLess(len(output.getvalue()), 16 * 1024 * 1024)
        rows = [json.loads(line) for line in output.getvalue().splitlines()]
        self.assertEqual(rows[0]['id'], 'large')
        self.assertEqual(rows[0]['error']['code'], 'RESPONSE_TOO_LARGE')
        self.assertIn('extrait', rows[0]['error']['message'])
        self.assertEqual(rows[1]['id'], 'after')
        self.assertIn('result', rows[1])

    def test_invalid_result_serialization_does_not_break_jsonl(self):
        requests = b'{"id":"bad","op":"status"}\n{"id":"after","op":"status"}\n'
        output = io.StringIO()
        with patch.object(self.engine, 'dispatch', side_effect=[{'value': float('nan')}, {'value': 1}]), \
                redirect_stderr(io.StringIO()):
            server.serve(self.engine, io.BytesIO(requests), output)
        rows = [json.loads(line) for line in output.getvalue().splitlines()]
        self.assertEqual(rows[0]['id'], 'bad')
        self.assertEqual(rows[0]['error']['code'], 'INTERNAL_ERROR')
        self.assertEqual(rows[1], {'id': 'after', 'result': {'value': 1}})

    def test_actual_stdio_process_survives_invalid_line_and_preserves_ids(self):
        requests = b'{broken}\n' + b'{"id":"a","op":"analyze","params":{"text":"Les chat dorment."}}\n' + b'{"id":"b","op":"conjugate","params":{"verb":"aller"}}\n'
        process = subprocess.run([sys.executable, str(ROOT / "engine/sillage/server.py"), "--stdio", "--data-dir", self.directory.name],
                                 input=requests, capture_output=True, timeout=30, cwd="/tmp")
        self.assertEqual(process.returncode, 0, process.stderr.decode())
        rows = [json.loads(line) for line in process.stdout.splitlines()]
        self.assertEqual([row["id"] for row in rows], [None, "a", "b"])
        self.assertTrue(rows[1]["result"]["issues"])
        self.assertGreaterEqual(len(rows[2]["result"]["tables"]), 22)

    def test_actual_rich_docx_jsonl_roundtrip_errors_and_oversize_recovery(self):
        path = Path(self.directory.name) / 'Export enrichi.docx'
        text = 'é 😀\tfin\nTitre\n'
        rich = {'sourceText': text, 'spans': [
            {'start': 0, 'length': 5, 'style': {'bold': True, 'italic': True, 'fontFamily': 'Georgia', 'fontSize': 13.5, 'foregroundColor': '#246C50'}},
        ], 'paragraphs': [
            {'start': 0, 'length': 10, 'alignment': 'right'},
            {'start': 10, 'length': 6, 'headingLevel': 2, 'listKind': 'ordered', 'listLevel': 1},
        ]}
        def line(identifier, operation, params):
            return json.dumps({'id': identifier, 'op': operation, 'params': params}, ensure_ascii=False).encode('utf-8') + b'\n'
        requests = line('stale', 'export_document', {'path': str(path), 'text': text, 'formatting': {**rich, 'sourceText': text.replace('é', 'é')}})
        requests += b' ' * (server.MAX_REQUEST_BYTES + 100) + b'\n'
        requests += line('export', 'export_document', {'path': str(path), 'text': text, 'formatting': rich})
        requests += line('import', 'import_document', {'path': str(path)})
        requests += line('split', 'export_document', {'path': str(path), 'text': text, 'formatting': {**rich, 'spans': [{'start': 3, 'length': 1, 'style': {}}]}})
        requests += line('recovered', 'import_document', {'path': str(path)})
        process = subprocess.run([sys.executable, str(ROOT / 'engine/sillage/server.py'), '--stdio', '--data-dir', self.directory.name],
                                 input=requests, capture_output=True, timeout=30, cwd='/tmp')
        self.assertEqual(process.returncode, 0, process.stderr.decode())
        rows = [json.loads(row) for row in process.stdout.splitlines()]
        self.assertEqual([row['id'] for row in rows], ['stale', None, 'export', 'import', 'split', 'recovered'])
        self.assertEqual(rows[0]['error']['code'], 'DOCUMENT_EXPORT_FAILED')
        self.assertEqual(rows[1]['error']['code'], 'REQUEST_TOO_LARGE')
        self.assertEqual(rows[2]['result']['path'], str(path))
        self.assertEqual(rows[3]['result']['text'].encode('utf-8'), text.encode('utf-8'))
        self.assertEqual(rows[3]['result']['formatting'], rich)
        self.assertEqual(rows[4]['error']['code'], 'DOCUMENT_EXPORT_FAILED')
        self.assertEqual(rows[5]['result'], rows[3]['result'])

    def test_request_cli(self):
        process = subprocess.run([sys.executable, str(ROOT / "engine/sillage/server.py"), "--request",
                                  '{"id":"cli","op":"search","params":{"query":"x"}}', "--data-dir", self.directory.name],
                                 capture_output=True, timeout=10)
        self.assertEqual(process.returncode, 0)
        self.assertEqual(json.loads(process.stdout)["id"], "cli")

    def test_new_lexical_request_validation_and_captured_article(self):
        from sillage.lexicon import Lexicon, SEARCH_MODES
        self.assertEqual(SEARCH_MODES, server.SEARCH_MODES)
        self.engine.lexicon = Lexicon(self.directory.name)
        result = {"word": "livre", "families": [], "citations": [], "cooccurrences": [],
                  "source": "Source de test", "license": "CC BY-SA 4.0", "scope": "Notice choisie", "message": None}
        calls = []
        def details(lexicon, word, *, entry_id, limit):
            calls.append((word, entry_id, limit))
            return result
        with patch.object(server.importlib, "import_module", return_value=SimpleNamespace(lexical_details=details)):
            response = self.request("lexical_details", {"word": "livre", "entryID": "article-verbe", "limit": 30})
            self.assertEqual(response["result"], result)
            self.assertEqual(calls, [("livre", "article-verbe", 30)])
            for params in ({"word": "x", "limit": True}, {"word": "x", "limit": 101},
                           {"word": "x", "entryID": 2}, {"word": "\ud800"}, {}):
                self.assertEqual(self.request("lexical_details", params)["error"]["code"], "INVALID_PARAMS")
            self.assertEqual(len(calls), 1)

    def test_lexical_details_missing_corpus_is_honest_and_service_survives(self):
        self.engine.lexicon = server.EmptyLexicon(Path(self.directory.name), "Corpus absent")
        response = self.request("lexical_details", {"word": "cheval"})
        self.assertEqual(response["result"]["citations"], [])
        self.assertIn("absent", response["result"]["message"])
        self.assertEqual(self.request("search", {"query": "ch?t", "mode": "anagram_wildcard"})["result"]["words"], [])

    def test_missing_new_modules_returns_actionable_errors_and_recovers(self):
        from sillage.lexicon import Lexicon
        self.engine.lexicon = Lexicon(self.directory.name)
        for operation, params, code in (
            ("lexical_details", {"word": "café"}, "LEXICAL_DETAILS_UNAVAILABLE"),
            ("import_document", {"path": "/absent.docx"}, "DOCUMENT_IMPORT_UNAVAILABLE"),
            ("export_document", {"path": "/absent.docx", "text": "texte"}, "DOCUMENT_EXPORT_UNAVAILABLE"),
        ):
            with self.subTest(operation=operation):
                with patch.object(server.importlib, "import_module", side_effect=ModuleNotFoundError("absent")):
                    response = self.request(operation, params)
                self.assertEqual(response["error"]["code"], code)
                self.assertIn("installation", response["error"]["message"])
                self.assertIn("result", self.request("search", {"query": "café", "mode": "exact"}))

    def test_companion_guides_and_all_issued_guide_ids_resolve(self):
        result = self.request("guides")["result"]
        self.assertGreaterEqual(len(result["articles"]), 20)
        self.assertEqual(self.request("guides", {"query": None})["result"], result)
        guide_ids = {article["id"] for article in result["articles"]}
        text = "Ils sont aller au marché. J'aime monter en haut: c'est utile ! Dans le but de réussir, je travaille. Jardin jardin jardin."
        issues = self.request("analyze", {"text": text})["result"]["issues"]
        linked = {issue["guideID"] for issue in issues if "guideID" in issue}
        self.assertTrue(linked)
        self.assertTrue(linked.issubset(guide_ids), linked - guide_ids)
        for guide_id in linked:
            found = self.request("guides", {"query": guide_id})["result"]["articles"]
            self.assertEqual(found[0]["id"], guide_id)


class PreparationTests(unittest.TestCase):
    def test_pinned_archive_files_and_licenses_verified(self):
        spec = importlib.util.spec_from_file_location("prepare_engine", ROOT / "tools/prepare-engine.py")
        module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(module)
        manifest = module.verify(ROOT / "engine/vendor")
        self.assertEqual(manifest["license"], "GPL-3.0")
        self.assertIn("LICENSE.fr.txt", manifest["files"])
        with tempfile.TemporaryDirectory() as directory:
            archive = Path(directory) / "corrupt.zip"
            archive.write_bytes(b"not the official archive")
            with self.assertRaisesRegex(ValueError, "SHA-256"):
                module.prepare(Path(directory) / "output", archive)


if __name__ == "__main__":
    unittest.main()
