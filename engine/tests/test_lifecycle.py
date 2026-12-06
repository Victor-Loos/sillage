"""A terminating GUI worker must reap its separate local inference process."""
import json
import os
from pathlib import Path
import signal
import subprocess
import sys
import tempfile
import time
import unittest

from test_rewrite import FIXTURE

ROOT = Path(__file__).resolve().parents[2]


@unittest.skipUnless(os.name == "posix", "The desktop app uses POSIX process signals")
class LifecycleTests(unittest.TestCase):
    def test_sigterm_unwinds_inference_and_reaps_runtime(self):
        with tempfile.TemporaryDirectory(prefix="sillage-lifecycle-") as directory:
            directory = Path(directory)
            model = directory / "local.gguf"
            model.write_bytes(b"GGUFfixture")
            runtime = directory / "llama-server"
            runtime.write_text(f"#!{sys.executable}\n" + FIXTURE, encoding="utf-8")
            runtime.chmod(0o755)
            pid_file = directory / "llama.pid"
            inference_started = directory / "inference.started"
            environment = dict(os.environ, SILLAGE_LLAMA_SERVER=str(runtime),
                               SILLAGE_TEST_PID=str(pid_file),
                               SILLAGE_TEST_INFERENCE_STARTED=str(inference_started),
                               SILLAGE_TEST_BEHAVIOR="generate_timeout")
            process = subprocess.Popen(
                [sys.executable, "-u", str(ROOT / "engine/sillage/server.py"),
                 "--stdio", "--data-dir", str(ROOT / "resources")],
                stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                text=True, env=environment)
            runtime_pid = None
            try:
                request = {"id": "lifecycle", "op": "rewrite", "params": {
                    "text": "Texte original à réviser.", "mode": "clarity", "modelPath": str(model)}}
                process.stdin.write(json.dumps(request) + "\n")
                process.stdin.flush()
                deadline = time.monotonic() + 5
                while not pid_file.exists() and time.monotonic() < deadline:
                    self.assertIsNone(process.poll(), "Le worker a quitté avant de lancer le runtime")
                    time.sleep(0.02)
                self.assertTrue(pid_file.exists(), "Le runtime local n’a pas démarré")
                runtime_pid = int(pid_file.read_text())
                while not inference_started.exists() and time.monotonic() < deadline:
                    self.assertIsNone(process.poll(), "Le worker a quitté avant le début de l’inférence")
                    time.sleep(0.02)
                self.assertTrue(inference_started.exists(), "L’inférence fixture n’a pas commencé")
                process.send_signal(signal.SIGTERM)
                process.communicate(timeout=5)
                self.assertEqual(process.returncode, 0)
                with self.assertRaises(ProcessLookupError):
                    os.kill(runtime_pid, 0)
            finally:
                if process.poll() is None:
                    process.kill()
                    process.communicate(timeout=5)
                if runtime_pid is not None:
                    try:
                        os.killpg(runtime_pid, signal.SIGKILL)
                    except ProcessLookupError:
                        pass
