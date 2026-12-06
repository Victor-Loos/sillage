#!/usr/bin/env python3
"""Check files eligible for the next Git commit, without staging or publishing."""
from pathlib import Path
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]
MAX_FILE_BYTES = 100 * 1024 * 1024


def main():
    result = subprocess.run(['git', 'ls-files', '--cached', '--others', '--exclude-standard', '-z'],
                            cwd=ROOT, check=True, stdout=subprocess.PIPE)
    problems, count, largest = [], 0, (0, '')
    for name in set(result.stdout.decode('utf-8').split('\0')) - {''}:
        path = ROOT / name
        if not path.exists() and not path.is_symlink():
            continue  # tracked deletion, not a new blob
        if path.is_symlink():
            target = Path(path.readlink())
            if target.is_absolute() or not path.resolve().is_relative_to(ROOT):
                problems.append(f'Lien non portable : {name}')
            continue
        if not path.is_file():
            continue
        count += 1
        size = path.stat().st_size
        if size > largest[0]:
            largest = size, name
        if size >= MAX_FILE_BYTES:
            problems.append(f'Fichier de 100 Mio ou plus : {name}')
        if path.suffix.lower() in {'.gguf', '.sqlite', '.sqlite3', '.db'}:
            problems.append(f'Donnée préparée à conserver hors Git : {name}')
        if path.name.startswith('.env') and path.name != '.env.example':
            problems.append(f'Configuration locale à conserver hors Git : {name}')
        if any(part in {'.venv', '.cache', '.build', '__pycache__', 'dist', 'runtime'} for part in Path(name).parts):
            problems.append(f'Répertoire généré à conserver hors Git : {name}')
    if problems:
        print('\n'.join(sorted(set(problems))), file=sys.stderr)
        return 1
    print(f'{count} fichiers publiables ; aucun corpus, modèle, runtime ou lien externe sélectionné.')
    print(f'Plus grand fichier : {largest[1]} ({largest[0]:,} octets).')
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
