"""Bundle only the pinned engine and small guides, never corpora or runtimes."""
import hashlib
import json
from pathlib import Path
import shutil
from setuptools.command.build_py import build_py


class BuildPy(build_py):
    def run(self):
        root = Path(__file__).parent
        # A prior in-place build may contain pre-monorepo adapters under sillage.
        # Never ship stale modules from another package layout.
        for package in ('sillage', 'sillage_server'):
            destination = Path(self.build_lib) / package
            sources = (root / 'engine/sillage', root / 'apps/server/sillage_server')
            if any(destination.resolve() == source.resolve() for source in sources):
                raise ValueError('Build output must not overwrite package sources')
            if destination.exists():
                shutil.rmtree(destination)
        super().run()
        target = Path(self.build_lib) / 'sillage' / '_bundled'
        vendor = root / 'engine' / 'vendor'
        manifest = json.loads((vendor / 'grammalecte-manifest.json').read_text())
        for name in ['grammalecte-manifest.json', *manifest['files']]:
            if name != 'grammalecte-manifest.json':
                digest = hashlib.sha256((vendor / name).read_bytes()).hexdigest()
                if digest != manifest['files'][name]:
                    raise ValueError(f'Grammalecte source modified: {name}')
            destination = target / 'vendor' / name
            destination.parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(vendor / name, destination)
        resources = root / 'resources'
        for name in ('guides-fr.json', 'CC-BY-SA-4.0.txt', 'LEXICON-NOTICE.txt', 'lexicon-source.json'):
            destination = target / 'Resources' / name
            destination.parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(resources / name, destination)
