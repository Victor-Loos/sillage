"""Real SQLite queries, source isolation, bounds and atomic preparation."""
import contextlib
import csv
import hashlib
import importlib.util
import io
import json
from pathlib import Path
import shutil
import sqlite3
import sys
import tempfile
import time
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / 'engine'))
from sillage.paths import DEFAULT_DATA_DIR
from sillage.lexicon import Lexicon
from sillage.lexical_explorer import (LexicalExplorer, edit_distance, mentioned_dates, original_reference_url,
                                     history_evidence, validate_filters, MAX_RESULTS)


def load(name, filename):
    spec = importlib.util.spec_from_file_location(name, ROOT / 'tools' / filename)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


lexicon_builder = load('explorer_lexicon_builder', 'prepare-lexicon.py')
builder = load('explorer_builder', 'prepare-lexical-explorer.py')


class ExplorerTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.temp = tempfile.TemporaryDirectory()
        cls.directory = Path(cls.temp.name)
        cls.path = cls.directory / 'lexicon.sqlite3'
        cls.output = cls.directory / 'explorer.sqlite3'
        cls.source = cls.directory / 'fixture.jsonl'
        data = [
            {'word': 'café', 'pos': 'noun', 'tags': ['masculine', 'singular'],
             'etymology_texts': ['Au XVIIe siècle, emprunt ; mention en 1654, réédition de 1900.'],
             'senses': [{'glosses': ['Boisson chaude obtenue du grain torréfié.'], 'topics': ['cuisine'],
                         'tags': ['familiar'], 'examples': [{'text': 'Un café chaud.', 'ref': 'Auteur, Livre, 1875, réédition 1999, page 1901'},
                                                           {'text': 'Un café sans référence.'}]}],
             'sounds': [{'ipa': '/ka.fe/'}], 'forms': [{'form': 'cafés', 'tags': ['plural']}]},
            {'word': 'café', 'pos': 'noun', 'etymology_texts': ['Autre homographe, origine distincte.'],
             'senses': [{'glosses': ['Débit de boissons.'], 'examples': [{'text': 'Au café.', 'ref': 'Autre auteur, 2002'}]}]},
            {'word': 'cafés', 'pos': 'noun', 'tags': ['plural'], 'senses': [{'glosses': ['Pluriel de café.'], 'form_of': [{'word': 'café'}]}]},
            {'word': 'cote', 'pos': 'noun', 'senses': [{'glosses': ['Valeur chiffrée.']}]},
            {'word': 'côte', 'pos': 'noun', 'senses': [{'glosses': ['Os du thorax.']}], 'sounds': [{'ipa': '/kot/'}]},
            {'word': 'cœur', 'pos': 'noun', 'senses': [{'glosses': ['Organe de la circulation.']}]},
            {'word': 'verre', 'pos': 'noun', 'senses': [{'glosses': ['Matière transparente.']}]},
            {'word': 'vert', 'pos': 'adj', 'senses': [{'glosses': ['De couleur verte.']}]},
            {'word': 'vers', 'pos': 'prep', 'senses': [{'glosses': ['Dans la direction de.']}]},
            {'word': 'chat', 'pos': 'noun', 'senses': [{'glosses': ['Félin domestique.']}], 'sounds': [{'ipa': '/ʃa/'}],
             'forms': [{'form': 'chats', 'ipas': ['/ʃo/']}]},
            {'word': 'chats', 'pos': 'noun', 'senses': [{'glosses': ['Pluriel de chat.'], 'form_of': [{'word': 'chat'}]}]},
            {'word': 'tache', 'pos': 'noun', 'senses': [{'glosses': ['Marque sur une surface.']}]},
            {'word': 'ache', 'pos': 'noun', 'senses': [{'glosses': ['Plante.']}]},
            {'word': 'chaud', 'pos': 'adj', 'senses': [{'glosses': ['Qui a une température élevée.']}], 'sounds': [{'ipa': '/ʃo/'}]},
            {'word': 'sang-froid', 'pos': 'noun', 'senses': [{'glosses': ['Maîtrise de soi.']}]},
            {'word': 'singe', 'pos': 'noun', 'senses': [{'glosses': ['Primate.']}]},
            {'word': 'signe', 'pos': 'noun', 'senses': [{'glosses': ['Indice.']}]},
            {'word': 'thé', 'pos': 'noun', 'senses': [{'glosses': ['Boisson infusée.']}], 'sounds': [{'ipa':'/te/'}]},
        ]
        cls.source.write_text('\n'.join(json.dumps({'lang_code': 'fr', **r}, ensure_ascii=False) for r in data))
        with contextlib.redirect_stderr(io.StringIO()):
            lexicon_builder.import_corpus(cls.source, cls.path, progress_every=0)
        cls.tsv = cls.directory / 'lexique.tsv'
        fields = ['ortho', 'phon', 'lemme', 'cgram', 'genre', 'nombre', 'nbsyll', 'freqlivres', 'freqfilms2', 'freqlemlivres', 'freqlemfilms2']
        with cls.tsv.open('w') as stream:
            writer = csv.writer(stream, delimiter='\t'); writer.writerow(fields)
            writer.writerows([
                ['café', 'kafe', 'café', 'NOM', 'm', 's', '2', '17.5', '31.2', '20', '40'],
                ['cafés', 'kafe', 'café', 'NOM', 'm', 'p', '2', '2.5', '8.8', '20', '40'],
                ['cœur', 'k9R', 'cœur', 'NOM', 'm', 's', '1', '40', '50', '45', '55'],
                ['verre', 'vER', 'verre', 'NOM', 'm', 's', '1', '0', '10', '5', '20'],
                ['vert', 'vER', 'vert', 'ADJ', 'm', 's', '1', '9', '8', '20', '30'],
                ['vers', 'vER', 'vers', 'PRE', '', '', '1', '100', '90', '100', '90'],
                ['chat', 'Sa', 'chat', 'NOM', 'm', 's', '1', '10', '20', '15', '25'],
                ['chats', 'Sa', 'chat', 'NOM', 'm', 'p', '1', '5', '5', '15', '25'],
                ['cote', 'kOt', 'cote', 'NOM', 'f', 's', '1', '42', '41', '42', '41'],
                ['ache', 'aS', 'ache', 'NOM', 'f', 's', '1', '', '', '', ''],
                # Same spelling but incompatible Lexique rows must not be mixed.
                ['chaud', 'So', 'chaud', 'ADJ', 'm', 's', '1', '100', '1', '100', '1'],
                ['chaud', 'So', 'chaud', 'ADJ', 'm', 's', '1', '1', '100', '1', '100'],
            ])
        cls.manifest = {'lexique': {'sha256': builder.file_hash(cls.tsv), 'license': 'CC BY-SA 4.0'}}
        with contextlib.redirect_stderr(io.StringIO()):
            cls.report = builder.build(cls.path, cls.tsv, cls.output, cls.manifest, progress_every=0)

    @classmethod
    def tearDownClass(cls):
        cls.temp.cleanup()

    def setUp(self):
        self.lexicon = Lexicon(self.path)
        self.explorer = LexicalExplorer(self.lexicon, self.output)
        self.assertIsNone(self.explorer.message)

    def tearDown(self):
        self.explorer.close(); self.lexicon.close()

    def words(self, query='', mode='all', **filters):
        return self.explorer.search(query, mode, filters)['words']

    def test_unicode_and_accents(self):
        self.assertEqual(self.words('CAFE\u0301', 'exact'), ['café'])
        self.assertEqual(set(self.words('cote', 'exact')), {'cote', 'côte'})
        self.assertEqual(self.words('cote', 'exact', exactAccents=True), ['cote'])
        self.assertEqual(self.words('COE', 'prefix'), ['cœur'])
        self.assertEqual(self.words('cœur', 'exact', minLength=5, maxLength=5), ['cœur'])

    def test_modes_are_useful_not_aliases(self):
        self.assertIn('café', self.words('caf', 'prefix'))
        self.assertIn('sang-froid', self.words('froid', 'suffix'))
        self.assertEqual(self.words('ang-fr', 'contains'), ['sang-froid'])
        self.assertEqual(self.words('ch?t', 'pattern'), ['chat'])
        self.assertEqual(self.words('signe', 'anagram'), ['singe'])
        self.assertNotIn('tache', self.words('tache', 'anagram'))
        self.assertEqual(self.words('ca?', 'anagram_wildcard'), [])
        self.assertEqual(self.words('ch?t', 'anagram_wildcard'), ['chat'])
        self.assertEqual(self.words('[chat]', 'pattern'), [])

    def test_definitions_literal_fts_and_and_semantics(self):
        self.assertEqual(self.words('boisson grain', 'definitions'), ['café'])
        self.assertEqual(self.words('boisson organe', 'definitions'), [])
        self.assertEqual(self.words('', 'all', definition='boisson grain', partsOfSpeech=['noun']), ['café'])
        self.assertEqual(self.words('BOISSON " OR *', 'definitions'), [])
        self.assertEqual(self.words('circulation', 'definitions'), ['cœur'])

    def test_real_phonetics_homophones_lemma_and_rhyme(self):
        self.assertEqual(set(self.words('verre', 'homophones')), {'vert', 'vers'})
        self.assertEqual(set(self.words('vER', 'phonetic')), {'verre', 'vert', 'vers'})
        self.assertEqual(self.words('ver', 'phonetic'), [])
        self.assertEqual(set(self.words('chat', 'lemma')), {'chat', 'chats'})
        self.assertIn('thé', self.words('café', 'rhyme'))
        self.assertNotIn('café', self.words('café', 'rhyme'))
        self.assertNotIn('chat', self.words('chaud', 'rhyme'))
        self.assertEqual(self.words('nonexistent', 'homophones'), [])

    def test_combinable_filters_and_multiset_letters(self):
        self.assertEqual(self.words('', 'all', partsOfSpeech=['noun'], minLength=4, maxLength=4,
                                    requiredLetters='ac', excludedLetters='e', lemma='chat', minSyllables=1,
                                    maxSyllables=1, minBooksFrequency=5, maxSubtitlesFrequency=25), ['chat'])
        self.assertEqual(self.words('', 'all', requiredLetters='cc'), [])
        self.assertEqual(self.words('', 'all', definition='boisson', registers=['familier'], domains=['cuisine'],
                                    genders=['m'], numbers=['s'], hasEtymology=True, hasCitation=True), ['café'])
        self.assertEqual(self.words('caf', 'prefix', headwordsOnly=True), ['café'])
        self.assertEqual(self.words('', 'all', multiword=True), ['sang-froid'])
        self.assertNotIn('chat', self.words('', 'all', excludeContains='chat', excludePartsOfSpeech=['adj']))
        self.assertNotIn('vert', self.words('', 'all', excludePartsOfSpeech=['adj']))

    def test_letter_multiplicity_matches_counter_for_short_and_long_criteria(self):
        from collections import Counter
        from sillage.lexical_explorer import _has_letters
        for surface in ('', 'abc', 'aabc', 'ééà猫', 'abcdefghijklmnopqrstuvwxyz' * 2):
            for required in ('', 'aa', 'cc', 'é猫', 'abcdefghijk', 'abcdefghijklmnopqrstuvwxyz' * 3):
                with self.subTest(surface=surface, required=required):
                    self.assertEqual(_has_letters(surface, required), int(not (Counter(required) - Counter(surface))))

    def test_wildcard_anagrams_match_exhaustive_reference_and_preserve_filters(self):
        from collections import Counter
        from sillage.lexicon import anagram_key, normalize
        queries = ('ch?t', 'ch??', '?', '??', 'cœ?r', 'aa?', 'été?', '猫?')
        filters = ({}, {'partsOfSpeech': ['noun']}, {'headwordsOnly': True, 'requiredLetters': 'a'})
        for query in queries:
            for selected_filters in filters:
                with self.subTest(query=query, filters=selected_filters):
                    normal = normalize(query)
                    required = Counter(anagram_key(query))
                    size = len(anagram_key(query)) + query.count('?')
                    # Exhaustive fixture reference follows the previous exact
                    # multiset/ASCII semantics, with filters applied before LIMIT.
                    candidates = self.explorer.search('', 'all', selected_filters or {'minLength': 0}, limit=200)['words']
                    expected = [word for word in candidates
                                if normalize(word) != normal and len(anagram_key(word)) == size
                                and all('a' <= c <= 'z' for c in anagram_key(word))
                                and not (required - Counter(anagram_key(word)))]
                    result = self.explorer.search(query, 'anagram_wildcard', selected_filters, limit=200)
                    self.assertEqual(result['words'], expected)
                    self.assertFalse(result['truncated'])
                    limited = self.explorer.search(query, 'anagram_wildcard', selected_filters, limit=1)
                    self.assertEqual(limited['words'], expected[:1])
                    self.assertEqual(limited['truncated'], len(expected) > 1)

    def test_numeric_filters_must_match_one_lexique_row(self):
        self.assertEqual(self.words('chaud', 'exact', minBooksFrequency=50, minSubtitlesFrequency=50), [])
        self.assertEqual(self.words('verre', 'exact', maxBooksFrequency=0), ['verre'])
        self.assertEqual(self.words('tache', 'exact', minBooksFrequency=0), [])

    def test_edit_distance(self):
        self.assertEqual(edit_distance('chat', 'chats', 1), 1)
        self.assertEqual(edit_distance('chat', 'caht', 1), 2)
        self.assertIn('chat', self.words('chot', 'nearby', maxDistance=1))
        self.assertNotIn('tache', self.words('chot', 'nearby', maxDistance=1))
        self.assertEqual(self.words('chat', 'nearby', maxDistance=0), ['chat'])

    def test_history_does_not_merge_homographs(self):
        entries = self.lexicon.lookup('café')['entries']
        first = next(e for e in entries if 'Au XVII' in (e['etymology'] or ''))
        second = next(e for e in entries if 'Autre homographe' in (e['etymology'] or ''))
        profile = self.explorer.profile('CAFE\u0301', first['id'])
        self.assertEqual(profile['selectedEntryID'], first['id'])
        self.assertNotIn('Autre auteur', str(profile['history']))
        self.assertIn('1875', str(profile['history']))
        self.assertIn('caf%C3%A9#fr', profile['history'][0]['sourceURL'])
        self.assertTrue(all(d['uncertain'] for e in profile['history'] for d in e['dates']))
        self.assertEqual(profile['meanings'][0]['registers'], ['familier'])
        self.assertEqual(len(self.explorer.profile('café', second['id'])['meanings']), 1)
        self.assertEqual(self.explorer.profile('café')['history'], [])
        self.assertIn('choisir', self.explorer.profile('café')['message'])
        self.assertEqual(self.explorer.profile('chat', first['id'])['frequencies'], [])

    def test_declared_inflection_scope_only(self):
        entry = next(e for e in self.lexicon.lookup('café')['entries'] if e.get('etymology', '').startswith('Au XVII'))
        self.assertTrue(self.explorer.profile('cafés', entry['id'])['history'])
        self.assertFalse(self.explorer.profile('chat', entry['id'])['history'])

    def test_frequency_units_zero_and_null(self):
        profile = self.explorer.profile('café')
        record = profile['frequencies'][0]
        self.assertEqual(record['booksPerMillion'], 17.5)
        self.assertEqual(record['subtitlesPerMillion'], 31.2)
        self.assertEqual(record['lemmaBooksPerMillion'], 20)
        self.assertIn('sans attribution', record['scope'])
        self.assertIn('million', record['scope'])
        self.assertEqual(self.explorer.profile('verre')['frequencies'][0]['booksPerMillion'], 0)
        self.assertEqual(self.explorer.profile('tache')['frequencies'], [])
        self.assertEqual(self.explorer.profile('côte')['frequencies'], [])
        self.assertIsNone(self.explorer.profile('ache')['frequencies'][0]['booksPerMillion'])
        self.assertEqual(self.words('ache', 'exact', minBooksFrequency=0), [])
        self.assertNotIn('curve', str(profile))

    def test_date_mentions_are_not_first_attestations(self):
        dates = mentioned_dates('Au XIIe siècle, en 1875 ; édition 1999', 'etymologyContext')
        self.assertEqual(next(d for d in dates if d['precision']=='centuryMention')['startYear'], 1101)
        self.assertTrue(all(d['uncertain'] for d in dates))
        self.assertFalse(any('first' in str(d) for d in dates))
        self.assertEqual(mentioned_dates('Auteur, 1875, page 1901', 'citationReference')[0]['label'], '1875')
        self.assertEqual(len(mentioned_dates('Auteur, 1875, page 1901', 'citationReference')), 1)
        bce = mentioned_dates('IIIe siècle av. J.-C. ; 1500 avant notre ère', 'etymologyContext')
        self.assertTrue(all(d['startYear'] is None and d['endYear'] is None for d in bce))
        self.assertEqual(len(bce), 2)
        self.assertEqual(original_reference_url({'ref':'Livre, https://fr.wikisource.org/wiki/Exemple.'}), 'https://fr.wikisource.org/wiki/Exemple')
        self.assertIsNone(original_reference_url({'ref':'Auteur, Livre, 1908'}))

    def test_page_ranges_are_not_dates_and_evidence_is_displayed(self):
        for pages in ('pages 1901–1903', 'pp. 1901-1903, 1905', 'p. 1901, 1902'):
            self.assertEqual([d['label'] for d in mentioned_dates('Auteur, 1875, ' + pages,
                                                                'citationReference')], ['1875'])
        raw = {'word': 'café', 'etymology_texts': ['x' * 12000 + ' en 1875'],
               'senses': [{'glosses': ['Boisson.'], 'examples': [None,
                   {'text': 'Le café.', 'ref': 'x' * 4000 + ', 1999'}]}]}
        history, meanings = history_evidence(raw)
        self.assertEqual(len(history), 2)
        self.assertTrue(all(not evidence['dates'] for evidence in history))
        self.assertTrue(meanings)
        self.assertEqual(len(mentioned_dates(' '.join(str(y) for y in range(1000, 2000)),
                                              'etymologyContext')), 12)

    def test_missing_selected_category_cannot_claim_other_frequencies(self):
        entry = self.lexicon.lookup('café')['entries'][0]
        from sillage.lexical_explorer import raw_record as decode
        def without_category(payload):
            raw = decode(payload)
            raw['pos'] = ''
            return raw
        with patch('sillage.lexical_explorer.raw_record', side_effect=without_category):
            result = self.explorer.profile('café', entry['id'])
        self.assertEqual(result['selectedEntryID'], entry['id'])
        self.assertEqual(result['frequencies'], [])

    def test_profile_resolution_obeys_query_budget_and_restores_connection(self):
        def costly_records(lexicon, normal):
            return lexicon._db.execute('WITH RECURSIVE n(x) AS (VALUES(0) UNION ALL '
                                      'SELECT x+1 FROM n WHERE x<100000) SELECT sum(x) FROM n').fetchall()
        with patch('sillage.lexical_details._records', side_effect=costly_records), \
             patch('sillage.lexical_explorer.QUERY_STEPS', 0):
            with self.assertRaisesRegex(ValueError, 'Aucun résultat partiel'):
                self.explorer.profile('café')
        self.assertTrue(self.explorer.profile('café')['choices'])
        self.assertEqual(self.lexicon._db.execute('PRAGMA busy_timeout').fetchone()[0], 5000)

    def test_locked_index_cannot_bypass_progress_timeout(self):
        with sqlite3.connect(self.output) as writer:
            writer.execute('BEGIN EXCLUSIVE')
            started = time.monotonic()
            with self.assertRaises(ValueError):
                self.explorer.search('café', 'exact')
            self.assertLess(time.monotonic() - started, 1)
        self.assertEqual(self.words('chat', 'exact'), ['chat'])

    def test_validation_hostile_and_broad_queries(self):
        invalid = [lambda: self.explorer.search('x'*129), lambda: self.explorer.search('\ud800'),
                   lambda: self.explorer.search('x', 'regex'), lambda: self.explorer.search('*', 'anagram_wildcard'),
                   lambda: self.explorer.search('abc???', 'anagram_wildcard'),
                   lambda: self.explorer.search('', 'all'), lambda: self.explorer.search('x', limit=True),
                   lambda: self.explorer.search('x', limit=201), lambda: self.explorer.search('x', filters={'unknown': True}),
                   lambda: validate_filters({'minLength': 8, 'maxLength': 4}),
                   lambda: validate_filters({'minBooksFrequency': float('nan')}),
                   lambda: validate_filters({'minBooksFrequency': 10**1000}),
                   lambda: validate_filters({'minLength': 10**1000}),
                   lambda: validate_filters({'maxDistance': 3}), lambda: validate_filters({'requiredLetters': 'a*'}),
                   lambda: self.explorer.search('', 'all', {'exactAccents': True}),
                   lambda: self.explorer.search('', 'nearby', {'maxDistance': 1}),
                   lambda: validate_filters({'genders': 'm'}), lambda: validate_filters({'hasCitation': 1})]
        for call in invalid:
            with self.subTest(call=call), self.assertRaises(ValueError): call()
        self.assertEqual(self.explorer.search("'; DROP TABLE entries;--", 'contains')['words'], [])
        result = self.explorer.search('*', 'pattern', limit=2)
        self.assertEqual(len(result['words']), 2); self.assertTrue(result['truncated'])
        self.assertLessEqual(len(self.explorer.search('*', 'pattern', limit=MAX_RESULTS)['words']), MAX_RESULTS)
        self.assertEqual(self.explorer.search('*', 'pattern', limit=0)['words'], [])
        with patch('sillage.lexical_explorer.QUERY_STEPS', 0):
            with self.assertRaisesRegex(ValueError, 'Aucun résultat partiel'):
                self.explorer._query('WITH RECURSIVE n(x) AS (VALUES(0) UNION ALL SELECT x+1 FROM n WHERE x<100000) SELECT sum(x) FROM n')
        self.assertEqual(self.words('chat', 'exact'), ['chat'])

    def test_index_plans_and_readonly(self):
        self.assertIn('INDEX', self.explorer.db.execute('EXPLAIN QUERY PLAN SELECT id FROM entries WHERE normal=?', ('chat',)).fetchone()[3])
        self.assertIn('INDEX', self.explorer.db.execute('EXPLAIN QUERY PLAN SELECT id FROM lexique WHERE phon=?', ('Sa',)).fetchone()[3])
        self.assertIn('VIRTUAL TABLE INDEX', self.explorer.db.execute('EXPLAIN QUERY PLAN SELECT rowid FROM definitions WHERE definitions MATCH ?', ('boisson',)).fetchone()[3])
        with self.assertRaises(sqlite3.OperationalError): self.explorer.db.execute('DELETE FROM entries')

    def test_absent_stale_and_corrupt_index(self):
        absent = LexicalExplorer(self.lexicon, self.directory/'absent.sqlite3')
        self.assertFalse(absent.search('chat')['available'])
        entry = self.lexicon.lookup('café')['entries'][0]
        self.assertTrue(absent.profile('café', entry['id'])['history'])
        stale = self.directory/'stale.sqlite3'
        with sqlite3.connect(stale) as db:
            db.execute('CREATE TABLE metadata(key,value)')
            db.execute('INSERT INTO metadata VALUES(?,?)', ('complete', 'false'))
        explorer = LexicalExplorer(self.lexicon, stale)
        self.assertIsNone(explorer.db); self.assertIn('périmé', explorer.message)
        with sqlite3.connect(stale) as db:
            db.execute('UPDATE metadata SET value=? WHERE key=?', ('true', 'complete'))
            db.executemany('INSERT INTO metadata VALUES(?,?)', [('version', '1'), ('lexicon_fingerprint', json.dumps('0'*64))])
        mismatched = LexicalExplorer(self.lexicon, stale)
        self.assertIsNone(mismatched.db)
        mismatched.close()
        explorer.close(); absent.close()

    def test_matching_provenance_does_not_accept_invalid_counts_or_schema(self):
        mutations = (('UPDATE metadata SET value=? WHERE key=?', (json.dumps([]), 'counts')),
                     ('ALTER TABLE entries RENAME COLUMN word TO missing_word', ()),
                     ('DROP TABLE tags', ()))
        for sql, params in mutations:
            with self.subTest(sql=sql):
                path = self.directory / 'invalid-schema.sqlite3'
                shutil.copyfile(self.output, path)
                with sqlite3.connect(path) as db:
                    db.execute(sql, params)
                explorer = LexicalExplorer(self.lexicon, path)
                self.assertIsNone(explorer.db)
                self.assertFalse(explorer.search('chat')['available'])
                explorer.close()

    def test_atomic_rebuild_rejects_bad_source(self):
        before = builder.file_hash(self.output)
        bad = {'lexique': {'sha256': '0'*64}}
        with self.assertRaises(ValueError): builder.build(self.path, self.tsv, self.output, bad)
        self.assertEqual(builder.file_hash(self.output), before)
        with patch.object(builder, 'raw_record', side_effect=ValueError('incomplete input')):
            with self.assertRaises(ValueError), contextlib.redirect_stderr(io.StringIO()):
                builder.build(self.path, self.tsv, self.output, self.manifest, progress_every=0)
        self.assertEqual(builder.file_hash(self.output), before)
        self.assertFalse(list(self.directory.glob('*.building-*')))
        self.assertEqual(self.report['counts']['lexique_rows'], 12)
        self.assertEqual(self.report['counts']['entries'], 18)

    def test_reproducible_database_bytes(self):
        other = self.directory/'reproduced.sqlite3'
        with contextlib.redirect_stderr(io.StringIO()):
            builder.build(self.path, self.tsv, other, self.manifest, progress_every=0)
        self.assertEqual(builder.file_hash(self.output), builder.file_hash(other))
        other.unlink()


class PreparedExplorerTests(unittest.TestCase):
    @unittest.skipUnless((DEFAULT_DATA_DIR / "explorer.sqlite3").is_file(), 'Prepared supplementary corpus not installed')
    def test_real_published_corpus_and_queries(self):
        lexicon = Lexicon(DEFAULT_DATA_DIR)
        explorer = LexicalExplorer(lexicon)
        try:
            self.assertIsNone(explorer.message)
            self.assertEqual(explorer.metadata['counts']['lexique_rows'], 142694)
            self.assertIn('vert', explorer.search('verre', 'homophones')['words'])
            self.assertIn('chat', explorer.search('chat', 'lemma', {'partsOfSpeech':['noun'], 'maxSyllables':1})['words'])
            self.assertTrue(explorer.search('rongeur', 'definitions', {'partsOfSpeech':['noun']})['words'])
            self.assertTrue(explorer.profile('sillage')['frequencies'])
            entry = lexicon.lookup('sillage')['entries'][0]
            profile = explorer.profile('sillage', entry['id'])
            self.assertTrue(any(e['dates'] for e in profile['history']))
            self.assertEqual(explorer.metadata['lexique_sha256'], json.loads((ROOT/'resources/explorer-manifest.json').read_text())['lexique']['sha256'])
        finally:
            explorer.close(); lexicon.close()


if __name__ == '__main__': unittest.main()
