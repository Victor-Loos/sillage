"""Preparation must reject incomplete receipts and preserve source archives."""
import importlib.util
import json
from pathlib import Path
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]


def load(name):
    spec = importlib.util.spec_from_file_location(name.replace('-', '_'), ROOT / 'tools' / (name + '.py'))
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


class PreparationRegressionTests(unittest.TestCase):
    def test_incomplete_or_modified_grammalecte_receipt_cannot_hide_missing_files(self):
        engine = load('prepare-engine')
        manifest = json.loads((ROOT / 'engine/vendor/grammalecte-manifest.json').read_text())
        with tempfile.TemporaryDirectory() as temporary:
            directory = Path(temporary)
            for files in ({}, {name: value for name, value in manifest['files'].items() if name != 'grammalecte/fr/gc_rules.py'},
                          {**manifest['files'], 'unexpected.py': '0' * 64}):
                with self.subTest(count=len(files)):
                    (directory / 'grammalecte-manifest.json').write_text(json.dumps({**manifest, 'files': files}))
                    with self.assertRaisesRegex(ValueError, 'liste des fichiers'):
                        engine.verify(directory)
        self.assertEqual(len(engine.verify(ROOT / 'engine/vendor')['files']), 48)

    def test_lexicon_output_cannot_replace_its_own_source_or_a_symlink_to_it(self):
        builder = load('prepare-lexicon')
        with tempfile.TemporaryDirectory() as temporary:
            source = Path(temporary) / 'source.jsonl'
            content = json.dumps({'word':'essai','lang_code':'fr','pos':'noun','senses':[{'glosses':['Un test.']}]})
            source.write_text(content)
            alias = source.with_name('alias.sqlite3')
            alias.symlink_to(source)
            for output in (source, alias):
                with self.subTest(output=output.name), self.assertRaisesRegex(ValueError, 'archive source'):
                    builder.import_corpus(source, output, progress_every=0)
                self.assertEqual(source.read_text(), content)
            self.assertFalse(list(Path(temporary).glob('*.building-*')))


if __name__ == '__main__':
    unittest.main()
