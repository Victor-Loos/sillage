#!/usr/bin/env python3
"""Validate prepared lexical databases read-only, without downloads or repair."""
import argparse
import json
from pathlib import Path
import sys

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / 'engine'))
from sillage.corpus_validation import CorpusValidationError, validate_corpora
from sillage.paths import DEFAULT_DATA_DIR


def _timeout_seconds(value):
    try:
        timeout = int(value)
    except ValueError:
        timeout = 0
    if not 1 <= timeout <= 3600:
        raise argparse.ArgumentTypeError('le délai doit être un entier de 1 à 3 600 secondes')
    return timeout


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--data-dir', type=Path, default=DEFAULT_DATA_DIR)
    parser.add_argument('--timeout-per-database', type=_timeout_seconds, default=600, metavar='SECONDS',
                        help='Délai par base, de 1 à 3 600 secondes (défaut : 600).')
    args = parser.parse_args(argv)
    try:
        result = validate_corpora(args.data_dir, timeout_per_database=args.timeout_per_database)
    except CorpusValidationError as error:
        print(f'Corpus non publiables : {error}', file=sys.stderr)
        return 1
    print(json.dumps(result, ensure_ascii=False, sort_keys=True))
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
