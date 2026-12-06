"""Read-only runtime verification must never fetch or repair files implicitly."""
import contextlib
import importlib.util
import io
import json
from pathlib import Path
import struct
import sys
import tempfile
import unittest
from unittest.mock import patch

APP = Path(__file__).resolve().parents[1]
spec = importlib.util.spec_from_file_location('sillage_prepare_native_python', APP / 'tools/prepare-python.py')
prepare = importlib.util.module_from_spec(spec)
spec.loader.exec_module(prepare)


class RuntimeVerificationTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.addCleanup(self.temporary.cleanup)
        self.assets = Path(self.temporary.name)
        self.runtime = self.assets / 'tools/runtime/arm64/python'
        self.addCleanup(patch.stopall)
        patch.object(prepare, 'DATA_HOME', self.assets).start()
        self.network = patch.object(prepare.urllib.request, 'urlopen', side_effect=AssertionError('No download during verification')).start()

    def make_runtime(self):
        for name in ('bin/python3', 'lib/libpython3.12.dylib'):
            file = self.runtime / name
            file.parent.mkdir(parents=True, exist_ok=True)
            file.write_bytes(struct.pack('<II', 0xFEEDFACF, 0x0100000C))
            file.chmod(0o755)
        (self.runtime / 'lib/python3.12/encodings').mkdir(parents=True, exist_ok=True)
        (self.runtime / 'lib/python3.12/encodings/__init__.py').write_text('')
        machine, digest = prepare.BUILDS['arm64']
        name = f'cpython-{prepare.VERSION}+{prepare.RELEASE}-{machine}-apple-darwin-install_only_stripped.tar.gz'
        url = f'https://github.com/astral-sh/python-build-standalone/releases/download/{prepare.RELEASE}/{name.replace("+", "%2B")}'
        marker = {'version':prepare.VERSION,'release':prepare.RELEASE,'arch':'arm64','sha256':digest,'url':url}
        (self.runtime / '.sillage-runtime.json').write_text(json.dumps(marker))

    def verify(self):
        with patch.object(sys, 'argv', ['prepare-python.py', '--arch', 'arm64', '--verify']), contextlib.redirect_stdout(io.StringIO()):
            prepare.main()

    def test_valid_prepared_runtime_is_verified_without_writing_receipts(self):
        self.make_runtime()
        before = {p.relative_to(self.runtime):p.read_bytes() for p in self.runtime.rglob('*') if p.is_file()}
        self.verify()
        after = {p.relative_to(self.runtime):p.read_bytes() for p in self.runtime.rglob('*') if p.is_file()}
        self.assertEqual(before, after)
        self.network.assert_not_called()

    def test_missing_runtime_fails_without_creating_files_or_downloading(self):
        with self.assertRaisesRegex(SystemExit, 'absent ou invalide'):
            self.verify()
        self.assertEqual(list(self.assets.iterdir()), [])
        self.network.assert_not_called()

    def test_wrong_architecture_and_tampered_receipts_are_rejected(self):
        self.make_runtime()
        (self.runtime / 'bin/python3').write_bytes(struct.pack('<II', 0xFEEDFACF, 0x01000007))
        with self.assertRaises(SystemExit): self.verify()
        self.make_runtime()
        (self.runtime / '.sillage-runtime.json').write_text('{}')
        with self.assertRaises(SystemExit): self.verify()
        self.network.assert_not_called()


if __name__ == '__main__': unittest.main()
