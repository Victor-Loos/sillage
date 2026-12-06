"""Real HTTP transfers with small files; no model download or inference in CI."""
import hashlib
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import importlib.util
import json
from pathlib import Path
import socket
import sys
import tempfile
import threading
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[2]
spec = importlib.util.spec_from_file_location("sillage_prepare_model", ROOT / "tools" / "prepare-model.py")
preparation = importlib.util.module_from_spec(spec)
sys.modules[spec.name] = preparation
spec.loader.exec_module(preparation)


class ModelPreparationTests(unittest.TestCase):
    def setUp(self):
        self.directory = tempfile.TemporaryDirectory(prefix="sillage models ")
        self.root = Path(self.directory.name)
        self.weights = b"GGUF" + bytes(range(256)) * 8192
        self.requests = []
        self.behavior = "ok"
        test = self

        class Handler(BaseHTTPRequestHandler):
            def log_message(self, *args):
                pass

            def do_GET(self):
                test.requests.append(self.headers.get("Range"))
                if test.behavior == "retry" and len(test.requests) == 1:
                    self.send_error(503)
                    return
                offset = int(self.headers.get("Range", "bytes=0-")[6:-1])
                if test.behavior == "ignore_range":
                    offset = 0
                self.send_response(206 if offset else 200)
                if offset:
                    start = offset + 1 if test.behavior == "bad_range" else offset
                    self.send_header("Content-Range", f"bytes {start}-{len(test.weights)-1}/{len(test.weights)}")
                data = test.weights[offset:]
                self.send_header("Content-Length", str(len(data)))
                self.end_headers()
                if test.behavior == "disconnect" and len(test.requests) == 1:
                    self.wfile.write(data[:preparation.CHUNK_SIZE])
                    self.wfile.flush()
                    self.connection.shutdown(socket.SHUT_RDWR)
                    self.connection.close()
                    return
                try:
                    self.wfile.write(data)
                except (BrokenPipeError, ConnectionResetError):
                    pass

        self.server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
        self.thread = threading.Thread(target=self.server.serve_forever, daemon=True)
        self.thread.start()
        self.artifact = preparation.Artifact("test.gguf", f"http://127.0.0.1:{self.server.server_port}/model",
                                             len(self.weights), hashlib.sha256(self.weights).hexdigest(), True)

    def tearDown(self):
        self.server.shutdown()
        self.server.server_close()
        self.thread.join()
        self.directory.cleanup()

    def download(self, attempts=2):
        with patch.object(preparation.time, "sleep"):
            return preparation.download(self.artifact, self.root, attempts=attempts, timeout=2)

    def test_streaming_download_and_existing_file_are_verified_offline(self):
        target = self.download()
        self.assertEqual(target.read_bytes(), self.weights)
        self.assertFalse((self.root / "test.gguf.part").exists())
        with patch.object(preparation.urllib.request, "urlopen", side_effect=AssertionError("Network forbidden")):
            self.assertEqual(self.download(), target)
        self.assertEqual(len(self.requests), 1)

    def test_resume_validates_content_range_and_full_hash(self):
        (self.root / "test.gguf.part").write_bytes(self.weights[:12345])
        self.assertEqual(self.download().read_bytes(), self.weights)
        self.assertEqual(self.requests, ["bytes=12345-"])

    def test_server_ignoring_range_restarts_instead_of_appending(self):
        self.behavior = "ignore_range"
        (self.root / "test.gguf.part").write_bytes(self.weights[:900])
        self.assertEqual(self.download().read_bytes(), self.weights)
        self.assertEqual(self.requests, ["bytes=900-"])

    def test_incorrect_range_is_never_appended_or_published(self):
        self.behavior = "bad_range"
        partial = self.root / "test.gguf.part"
        partial.write_bytes(self.weights[:900])
        with self.assertRaises(OSError):
            self.download()
        self.assertEqual(partial.read_bytes(), self.weights[:900])
        self.assertFalse((self.root / "test.gguf").exists())

    def test_interrupted_transfer_retries_from_saved_offset(self):
        self.behavior = "disconnect"
        self.assertEqual(self.download().read_bytes(), self.weights)
        self.assertEqual(self.requests, [None, f"bytes={preparation.CHUNK_SIZE}-"])

    def test_retry_transient_http_error(self):
        self.behavior = "retry"
        self.assertEqual(self.download().read_bytes(), self.weights)
        self.assertEqual(len(self.requests), 2)

    def test_corrupted_resume_is_rejected_and_not_published(self):
        partial = self.root / "test.gguf.part"
        partial.write_bytes(b"GGUFcorrupted partial")
        with self.assertRaisesRegex(ValueError, "SHA-256"):
            self.download()
        self.assertFalse(partial.exists())
        self.assertFalse((self.root / "test.gguf").exists())

    def test_complete_partial_is_verified_before_publishing_without_network(self):
        (self.root / "test.gguf.part").write_bytes(self.weights)
        with patch.object(preparation.urllib.request, "urlopen", side_effect=AssertionError("Network forbidden")):
            self.assertEqual(self.download().read_bytes(), self.weights)

    def test_size_hash_and_header_are_independent_checks(self):
        source = self.root / "source.gguf"
        source.write_bytes(self.weights[:-1])
        with self.assertRaisesRegex(ValueError, "Taille"):
            preparation.verify_artifact(source, self.artifact)
        altered = b"GGUF" + b"x" * (len(self.weights) - 4)
        source.write_bytes(altered)
        with self.assertRaisesRegex(ValueError, "SHA-256"):
            preparation.verify_artifact(source, self.artifact)
        bad_header = b"HTML" + self.weights[4:]
        source.write_bytes(bad_header)
        artifact = preparation.Artifact("source.gguf", "unused", len(bad_header), hashlib.sha256(bad_header).hexdigest(), True)
        with self.assertRaisesRegex(ValueError, "En-tête GGUF"):
            preparation.verify_artifact(source, artifact)

    def test_corrupt_existing_target_does_not_trigger_a_download(self):
        (self.root / "test.gguf").write_bytes(b"GGUFbad")
        with self.assertRaisesRegex(ValueError, "Taille"):
            self.download()
        self.assertEqual(self.requests, [])

    def test_failed_transfer_retains_partial_for_next_invocation(self):
        self.behavior = "disconnect"
        with self.assertRaises(OSError):
            self.download(attempts=1)
        partial = self.root / "test.gguf.part"
        self.assertEqual(partial.stat().st_size, preparation.CHUNK_SIZE)
        self.assertFalse((self.root / "test.gguf").exists())
        self.assertEqual(self.download().read_bytes(), self.weights)

    def test_offline_import_manifest_and_notice_verification(self):
        source = self.root / "source.gguf"
        source.write_bytes(self.weights)
        destination = self.root / "Models"
        with patch.dict(preparation.MODELS, {"Q5_K_M": self.artifact}), patch.object(preparation, "NOTICES", ()):
            manifest = preparation.prepare(destination, local_model=source)
            with patch.object(preparation.urllib.request, "urlopen", side_effect=AssertionError("Network forbidden")):
                self.assertEqual(preparation.verify(destination), manifest)
                (destination / "NOTICE.txt").write_text("changed")
                with self.assertRaisesRegex(ValueError, "notice"):
                    preparation.verify(destination)
                (destination / "NOTICE.txt").write_text(preparation.NOTICE, "utf-8")
                manifest["revision"] = "main"
                preparation.write_json(destination / "model-manifest.json", manifest)
                with self.assertRaisesRegex(ValueError, "manifeste"):
                    preparation.verify(destination)

    def test_official_pins_quality_default_and_committed_profile(self):
        profile = json.loads((ROOT / "resources" / "model-profile.json").read_text("utf-8"))
        self.assertEqual(profile, preparation.profile())
        self.assertEqual(profile["id"], "m1-16gb")
        self.assertEqual(profile["contextSize"], 8192)
        self.assertEqual(profile["timeoutSeconds"], 300)
        self.assertEqual(profile["temperature"], 0.05)
        self.assertFalse(profile["estimatedMemory"]["measured"])
        for variant, artifact in preparation.MODELS.items():
            self.assertIn("/resolve/" + preparation.REVISION + "/", artifact.url)
            self.assertNotIn("/main/", artifact.url)
            self.assertEqual(preparation.profile(variant)["modelFile"], artifact.filename)
        self.assertEqual(preparation.MODELS["Q5_K_M"].size, 6059268512)
        self.assertEqual(preparation.MODELS["Q4_K_M"].size, 5198911904)


if __name__ == "__main__":
    unittest.main()
