"""Read-only validation of the three prepared lexical databases at build time.

This deliberately runs outside application startup: full SQLite integrity scans,
schema, row counts and provenance verify the databases that will be distributed.
"""
from __future__ import annotations

from contextlib import contextmanager
import json
from pathlib import Path
import re
import sqlite3
import time

from .lexical_details import VERSION as USAGE_VERSION, provenance
from .lexical_explorer import VERSION as EXPLORER_VERSION
from .lexicon import SCHEMA_VERSION

_METADATA_BYTES = 65_536
_SHA256 = re.compile(r"[0-9a-f]{64}")
_SCHEMAS = {
    'lexicon': {
        'metadata': 'key,value', 'sources': 'id,metadata',
        'entries': 'id,uid,word,normal,pos,is_form,source_id,payload',
        'aliases': 'normal,entry_id', 'lemma_links': 'entry_id,lemma',
        'words': 'id,word,normal,signature,priority', 'rhymes': 'rhyme,word_id',
        'word_fts': 'rowid,normal', 'short_fts': 'rowid,grams',
    },
    'usage': {
        'metadata': 'key,value', 'sentences': 'id,entry_uid,entry_word,text',
        'postings': 'token,sentence_id',
    },
    'explorer': {
        'metadata': 'key,value',
        'entries': 'id,uid,word,normal,exact,pos,is_form,letters,length,normal_length,signature,multiword,has_etymology,has_citation',
        'tags': 'kind,tag,entry_id', 'rhymes': 'rhyme,entry_id',
        'definitions': 'rowid,text',
        'lexique': 'id,word,normal,exact,lemma,lemma_normal,source_pos,pos,gender,number,phon,syllables,books,subtitles,lemma_books,lemma_subtitles',
    },
}
_INDEXES = {
    'lexicon': ('entries_normal', 'words_normal', 'words_signature', 'rhymes_word'),
    'explorer': ('entries_normal', 'entries_exact', 'entries_length', 'entries_normal_length',
                 'entries_signature', 'entries_pos', 'lexique_normal', 'lexique_exact',
                 'lexique_phon', 'lexique_lemma', 'rhymes_entry'),
    'usage': (),
}


class CorpusValidationError(ValueError):
    """A prepared database cannot safely be included in a complete bundle."""


@contextmanager
def _database(path: Path, label: str, timeout: float):
    if not path.is_file():
        raise CorpusValidationError(f'{label}.sqlite3 : fichier absent.')
    db = None
    expired = False
    try:
        db = sqlite3.connect(path.resolve().as_uri() + '?mode=ro', uri=True, timeout=0)
        db.execute('PRAGMA query_only=ON')
        db.execute('PRAGMA cache_size=-8192')
        db.execute('PRAGMA temp_store=FILE')
        deadline = time.monotonic() + timeout
        def progress():
            nonlocal expired
            expired = time.monotonic() > deadline
            return expired
        db.set_progress_handler(progress, 10_000)
        yield db
    except CorpusValidationError:
        raise
    except sqlite3.Error as error:
        if db is not None and expired:
            raise CorpusValidationError(f'{label}.sqlite3 : délai de vérification dépassé ({timeout:g} secondes). Augmentez le délai pour ce support de stockage.') from None
        raise CorpusValidationError(f'{label}.sqlite3 : base illisible, incomplète ou incompatible.') from error
    except (ValueError, TypeError, KeyError, OSError, RecursionError) as error:
        raise CorpusValidationError(f'{label}.sqlite3 : base illisible, incomplète ou incompatible.') from error
    finally:
        if db is not None:
            db.close()


def _check_schema_and_pages(db, label, path, full_integrity):
    # Fetch one row as well as compiling each query: missing columns, broken
    # virtual tables and unreadable root pages must not pass a LIMIT 0 check.
    for table, columns in _SCHEMAS[label].items():
        if table == 'short_fts':
            # Contentless FTS with columnsize=0 cannot be scanned. Compile its
            # columns, then exercise an actual inverted-index lookup.
            db.execute(f'SELECT {columns} FROM {table} LIMIT 0')
            db.execute("SELECT rowid FROM short_fts WHERE short_fts MATCH 'g61' LIMIT 1").fetchone()
        else:
            db.execute(f'SELECT {columns} FROM {table} LIMIT 1').fetchone()
    existing = {row[0] for row in db.execute("SELECT name FROM sqlite_master WHERE type='index'")}
    if not set(_INDEXES[label]) <= existing:
        raise CorpusValidationError(f'{label}.sqlite3 : index de recherche requis absent.')
    page_size = db.execute('PRAGMA page_size').fetchone()[0]
    page_count = db.execute('PRAGMA page_count').fetchone()[0]
    if page_count < 1 or page_size * page_count != path.stat().st_size:
        raise CorpusValidationError(f'{label}.sqlite3 : taille SQLite incohérente ou copie incomplète.')
    if full_integrity:
        integrity = db.execute('PRAGMA quick_check(1)').fetchall()
        if integrity != [('ok',)]:
            raise CorpusValidationError(f'{label}.sqlite3 : contrôle d’intégrité SQLite en échec.')


def _metadata(db, label):
    rows = db.execute('SELECT key,substr(value,1,?),length(value) FROM metadata LIMIT 65',
                      (_METADATA_BYTES + 1,)).fetchall()
    if len(rows) > 64 or any(not isinstance(row[0], str) or not isinstance(row[1], str)
                             or row[2] > _METADATA_BYTES for row in rows):
        raise CorpusValidationError(f'{label}.sqlite3 : métadonnées hors limites.')
    result = {key: json.loads(value) for key, value, _ in rows}
    if len(result) != len(rows) or result.get('complete') is not True:
        raise CorpusValidationError(f'{label}.sqlite3 : préparation incomplète.')
    if not isinstance(result.get('counts'), dict):
        raise CorpusValidationError(f'{label}.sqlite3 : comptages absents.')
    return result


def _count(db, metadata, label, table, key, *, positive=False):
    expected = metadata['counts'].get(key)
    if type(expected) is not int or expected < (1 if positive else 0):
        raise CorpusValidationError(f'{label}.sqlite3 : comptage {key} invalide.')
    actual = db.execute(f'SELECT count(*) FROM {table}').fetchone()[0]
    if actual != expected:
        raise CorpusValidationError(f'{label}.sqlite3 : comptage {key} différent des données.')
    return actual


def validate_corpora(data_dir: str | Path, *, full_integrity: bool = True, timeout_per_database: float = 600) -> dict:
    """Validate all prepared DBs without writes, downloads or fallback results.

    The check is suitable for explicit preparation/build validation, not for each
    interactive request. Full SQLite page scans are enabled by default; this may read several GiB.
    A failed check raises CorpusValidationError atomically.
    """
    if not 0 < timeout_per_database <= 3600:
        raise ValueError('Le délai de vérification doit être compris entre 0 et 3 600 secondes.')
    directory = Path(data_dir).expanduser().resolve()
    paths = {name: directory / f'{name}.sqlite3' for name in _SCHEMAS}
    report = {}
    with _database(paths['lexicon'], 'lexicon', timeout_per_database) as lexicon:
        _check_schema_and_pages(lexicon, 'lexicon', paths['lexicon'], full_integrity)
        meta = _metadata(lexicon, 'lexicon')
        if type(meta.get('schema_version')) is not int or meta['schema_version'] != SCHEMA_VERSION:
            raise CorpusValidationError('lexicon.sqlite3 : version de schéma incompatible.')
        entries = _count(lexicon, meta, 'lexicon', 'entries', 'entries', positive=True)
        words = _count(lexicon, meta, 'lexicon', 'words', 'searchable_words', positive=True)
        fingerprint, identity = provenance(lexicon, paths['lexicon'])
        report['lexicon'] = {'entries': entries, 'searchableWords': words, 'fingerprint': fingerprint}
        with _database(paths['usage'], 'usage', timeout_per_database) as usage:
            _check_schema_and_pages(usage, 'usage', paths['usage'], full_integrity)
            meta = _metadata(usage, 'usage')
            if type(meta.get('version')) is not int or meta['version'] != USAGE_VERSION or meta.get('lexicon_fingerprint') != fingerprint:
                raise CorpusValidationError('usage.sqlite3 : version ou provenance différente du lexique.')
            if meta.get('lexicon_identity') != identity or type(meta['counts'].get('entries_scanned')) is not int or meta['counts']['entries_scanned'] != entries:
                raise CorpusValidationError('usage.sqlite3 : identité du lexique incohérente.')
            sentences = _count(usage, meta, 'usage', 'sentences', 'sentences')
            postings = _count(usage, meta, 'usage', 'postings', 'postings')
            report['usage'] = {'sentences': sentences, 'postings': postings}
        with _database(paths['explorer'], 'explorer', timeout_per_database) as explorer:
            _check_schema_and_pages(explorer, 'explorer', paths['explorer'], full_integrity)
            meta = _metadata(explorer, 'explorer')
            if type(meta.get('version')) is not int or meta['version'] != EXPLORER_VERSION or meta.get('lexicon_fingerprint') != fingerprint:
                raise CorpusValidationError('explorer.sqlite3 : version ou provenance différente du lexique.')
            if not isinstance(meta.get('lexique_sha256'), str) or not _SHA256.fullmatch(meta['lexique_sha256']):
                raise CorpusValidationError('explorer.sqlite3 : empreinte de la source Lexique absente.')
            explorer_entries = _count(explorer, meta, 'explorer', 'entries', 'entries', positive=True)
            if explorer_entries != entries:
                raise CorpusValidationError('explorer.sqlite3 : notices différentes du lexique.')
            lexique = _count(explorer, meta, 'explorer', 'lexique', 'lexique_rows', positive=True)
            definitions = _count(explorer, meta, 'explorer', 'definitions', 'definition_documents')
            report['explorer'] = {'entries': explorer_entries, 'lexiqueRows': lexique,
                                  'definitionDocuments': definitions}
    return {'available': True, 'validation': 'schema-provenance-counts-sqlite-quick-check' if full_integrity else 'schema-provenance-counts-sqlite-headers',
            'fullIntegrity': full_integrity, 'corpora': report}
