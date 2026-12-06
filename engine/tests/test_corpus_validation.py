"""Reject corrupt, incomplete or cross-lexicon data before distributing a bundle."""
import contextlib
import csv
import importlib.util
import io
import json
from pathlib import Path
import shutil
import sqlite3
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / 'engine'))
from sillage.corpus_validation import CorpusValidationError, validate_corpora


def _load(name, filename):
    spec = importlib.util.spec_from_file_location(name, ROOT / 'tools' / filename)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def build_corpora(directory: Path, *, word='café'):
    """Small real builder outputs shared with native packaging regression tests."""
    directory.mkdir(parents=True, exist_ok=True)
    lexicon_builder = _load('corpus_test_lexicon', 'prepare-lexicon.py')
    usage_builder = _load('corpus_test_usage', 'prepare-usage-index.py')
    explorer_builder = _load('corpus_test_explorer', 'prepare-lexical-explorer.py')
    source = directory / 'fixture.jsonl'
    source.write_text(json.dumps({'lang_code':'fr','word':word,'pos':'noun',
        'senses':[{'glosses':['Une boisson.'],'examples':[{'text':f'Un {word} chaud.'}]}]}, ensure_ascii=False)+'\n')
    lexique = directory / 'lexique.tsv'
    with lexique.open('w') as stream:
        writer = csv.writer(stream, delimiter='\t')
        writer.writerow(['ortho','phon','lemme','cgram','genre','nombre','nbsyll','freqlivres','freqfilms2','freqlemlivres','freqlemfilms2'])
        writer.writerow([word,'kafe',word,'NOM','m','s','2','1','2','3','4'])
    with contextlib.redirect_stderr(io.StringIO()):
        lexicon_builder.import_corpus(source, directory/'lexicon.sqlite3', progress_every=0)
        usage_builder.build(directory/'lexicon.sqlite3', directory/'usage.sqlite3', progress_every=0)
        explorer_builder.build(directory/'lexicon.sqlite3', lexique, directory/'explorer.sqlite3',
                               {'lexique':{'sha256':explorer_builder.file_hash(lexique)}}, progress_every=0)


class CorpusValidationTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.fixture = tempfile.TemporaryDirectory()
        cls.source = Path(cls.fixture.name)
        build_corpora(cls.source)
        cls.other = cls.source/'other'
        build_corpora(cls.other, word='thé')

    @classmethod
    def tearDownClass(cls):
        cls.fixture.cleanup()

    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.directory = Path(self.temp.name)
        for name in ('lexicon','usage','explorer'):
            shutil.copyfile(self.source/f'{name}.sqlite3', self.directory/f'{name}.sqlite3')

    def mutate(self, label, sql, parameters=()):
        with sqlite3.connect(self.directory/f'{label}.sqlite3') as db:
            db.execute(sql, parameters)

    def test_real_builder_outputs_pass_without_modifying_files(self):
        before = {p.name:(p.read_bytes(),p.stat().st_mtime_ns) for p in self.directory.iterdir()}
        result = validate_corpora(self.directory)
        self.assertTrue(result['available'])
        self.assertEqual(result['corpora']['lexicon']['entries'],1)
        self.assertEqual(result['corpora']['usage']['sentences'],1)
        self.assertEqual(result['corpora']['explorer']['lexiqueRows'],1)
        self.assertEqual(before,{p.name:(p.read_bytes(),p.stat().st_mtime_ns) for p in self.directory.iterdir()})

    def test_full_page_scan_is_default_and_truncated_copy_is_rejected(self):
        self.assertTrue(validate_corpora(self.directory)['fullIntegrity'])
        path = self.directory / 'explorer.sqlite3'
        path.write_bytes(path.read_bytes()[:-4096])
        with self.assertRaises(CorpusValidationError):
            validate_corpora(self.directory)

    def test_every_database_is_required_and_corrupt_bytes_are_rejected(self):
        for name in ('lexicon','usage','explorer'):
            with self.subTest(name=name):
                path=self.directory/f'{name}.sqlite3'; good=path.read_bytes()
                path.unlink()
                with self.assertRaises(CorpusValidationError): validate_corpora(self.directory)
                path.write_bytes(b'not SQLite')
                with self.assertRaises(CorpusValidationError): validate_corpora(self.directory)
                path.write_bytes(good)

    def test_indexes_must_be_complete_and_match_the_current_lexicon(self):
        for name in ('usage','explorer'):
            with self.subTest(name=name):
                path=self.directory/f'{name}.sqlite3';good=path.read_bytes()
                self.mutate(name,"UPDATE metadata SET value='false' WHERE key='complete'")
                with self.assertRaisesRegex(CorpusValidationError,'incomplète'): validate_corpora(self.directory)
                path.write_bytes(good)
                shutil.copyfile(self.other/f'{name}.sqlite3',path)
                with self.assertRaisesRegex(CorpusValidationError,'provenance'): validate_corpora(self.directory)
                path.write_bytes(good)

    def test_schema_and_search_indexes_are_verified(self):
        for name, sql in [('usage','DROP TABLE postings'),('explorer','DROP TABLE tags'),
                          ('lexicon','DROP INDEX words_signature')]:
            with self.subTest(name=name):
                path=self.directory/f'{name}.sqlite3';good=path.read_bytes()
                self.mutate(name,sql)
                with self.assertRaises(CorpusValidationError):validate_corpora(self.directory)
                path.write_bytes(good)

    def test_valid_sqlite_with_missing_rows_is_rejected(self):
        for name, sql in [('usage','DELETE FROM postings'),('explorer','DELETE FROM lexique')]:
            with self.subTest(name=name):
                path=self.directory/f'{name}.sqlite3';good=path.read_bytes()
                self.mutate(name,sql)
                with self.assertRaisesRegex(CorpusValidationError,'comptage'):validate_corpora(self.directory)
                path.write_bytes(good)

    def test_invalid_metadata_and_wrong_lexicon_counts_are_rejected(self):
        for name, key, value in [('lexicon','counts',{'entries':2,'searchable_words':1}),
                                 ('usage','counts',{'entries_scanned':1,'sentences':True,'postings':3}),
                                 ('explorer','lexique_sha256','invalid')]:
            with self.subTest(name=name):
                path=self.directory/f'{name}.sqlite3';good=path.read_bytes()
                self.mutate(name,'UPDATE metadata SET value=? WHERE key=?',(json.dumps(value),key))
                with self.assertRaises(CorpusValidationError):validate_corpora(self.directory)
                path.write_bytes(good)

    def test_sqlite_deadline_has_an_explicit_diagnostic(self):
        # Use actual SQLite work and its progress handler, while controlling time
        # so this regression never needs to wait for the production deadline.
        with sqlite3.connect(self.directory/'lexicon.sqlite3') as db:
            db.executemany('INSERT INTO aliases(normal,entry_id) VALUES (?,1)',
                           ((f'fixture{i}',) for i in range(20_000)))
        ticks = iter((0, 2))
        with patch('sillage.corpus_validation.time.monotonic', side_effect=lambda: next(ticks, 2)):
            with self.assertRaisesRegex(CorpusValidationError, r'lexicon.sqlite3 : délai de vérification dépassé \(1 secondes\)'):
                validate_corpora(self.directory, timeout_per_database=1)

    def test_command_line_uses_real_validator_and_fails_cleanly(self):
        result=subprocess.run([sys.executable,str(ROOT/'tools/verify-corpora.py'),'--data-dir',str(self.directory)],
                              capture_output=True,text=True)
        self.assertEqual(result.returncode,0,result.stderr)
        self.assertTrue(json.loads(result.stdout)['available'])
        (self.directory/'usage.sqlite3').write_bytes(b'corrupted index')
        result=subprocess.run([sys.executable,str(ROOT/'tools/verify-corpora.py'),'--data-dir',str(self.directory)],
                              capture_output=True,text=True)
        self.assertEqual(result.returncode,1)
        self.assertEqual(result.stdout,'')
        self.assertIn('usage.sqlite3',result.stderr)
        self.assertNotIn('Traceback',result.stderr)

    def test_command_line_timeout_is_bounded(self):
        for timeout in ('0','3601','bad'):
            with self.subTest(timeout=timeout):
                result=subprocess.run([sys.executable,str(ROOT/'tools/verify-corpora.py'),
                                       '--timeout-per-database',timeout],capture_output=True,text=True)
                self.assertEqual(result.returncode,2)
                self.assertEqual(result.stdout,'')
                self.assertIn('entier de 1 à 3 600',result.stderr)
                self.assertNotIn('Traceback',result.stderr)


if __name__ == '__main__':
    unittest.main()
