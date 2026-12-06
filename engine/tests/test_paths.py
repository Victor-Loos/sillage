"""Source, wheel and native bundle use the same portable resource contract."""
import contextlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
PATHS_SOURCE = ROOT / 'engine/sillage/paths.py'
FIELDS = ('ROOT', 'RESOURCE_DIR', 'VENDOR_DIR', 'DATA_HOME', 'PREPARED_DATA_DIR', 'DEFAULT_DATA_DIR', 'MODELS_DIR', 'CACHE_DIR', 'RUNTIME_DIR')


@contextlib.contextmanager
def temporary_directory():
    # macOS keeps temporary directories under the symlinked /var, while paths.py
    # resolves every location. Yielding the resolved path keeps the comparisons
    # meaningful on macOS as well as on the Linux runners.
    with tempfile.TemporaryDirectory() as tmp:
        yield Path(tmp).resolve()


class PortablePathTests(unittest.TestCase):
    def read_paths(self, source, values=None):
        environment = {k: v for k, v in os.environ.items() if not k.startswith('SILLAGE_')}
        environment.update(values or {})
        code = ('import json,runpy; d=runpy.run_path(' + repr(str(source)) + '); '
                'print(json.dumps({k:str(d[k]) for k in ' + repr(FIELDS) + '}))')
        result = subprocess.run([sys.executable, '-I', '-c', code], check=True, capture_output=True, text=True, env=environment)
        return json.loads(result.stdout)

    def write_paths(self, directory):
        directory.mkdir(parents=True)
        destination = directory / 'paths.py'
        shutil.copyfile(PATHS_SOURCE, destination)
        return destination

    def test_clean_source_checkout_uses_versioned_small_resources_without_external_data(self):
        with temporary_directory() as tmp:
            root = Path(tmp) / 'checkout'
            source = self.write_paths(root / 'engine/sillage')
            (root / 'engine/vendor').mkdir()
            # Resource paths stay stable even if the engine receipt needs repair.
            (root / 'resources').mkdir()
            paths = self.read_paths(source)
            self.assertEqual(paths['ROOT'], str(root))
            self.assertEqual(paths['RESOURCE_DIR'], str(root / 'resources'))
            self.assertEqual(paths['DEFAULT_DATA_DIR'], str(root / 'resources'))
            self.assertEqual(paths['VENDOR_DIR'], str(root / 'engine/vendor'))
            self.assertEqual(paths['DATA_HOME'], str(Path(tmp) / 'sillage-data'))

    def test_explicit_external_locations_are_independent_of_checkout_and_cwd(self):
        with temporary_directory() as tmp:
            root = Path(tmp) / 'checkout'
            source = self.write_paths(root / 'engine/sillage')
            (root / 'engine/vendor').mkdir()
            (root / 'engine/vendor/grammalecte-manifest.json').write_text('{}')
            home = Path(tmp) / 'prepared'
            (home / 'Resources').mkdir(parents=True)
            paths = self.read_paths(source, {'SILLAGE_DATA_HOME': str(home)})
            self.assertEqual(paths['DEFAULT_DATA_DIR'], str(home / 'Resources'))
            self.assertEqual(paths['CACHE_DIR'], str(home / '.cache'))
            self.assertEqual(paths['RUNTIME_DIR'], str(home / 'tools/runtime'))
            custom = Path(tmp) / 'corpus'
            models = Path(tmp) / 'weights'
            paths = self.read_paths(source, {'SILLAGE_DATA_HOME': str(home), 'SILLAGE_DATA_DIR': str(custom), 'SILLAGE_MODELS_DIR': str(models)})
            self.assertEqual(paths['DEFAULT_DATA_DIR'], str(custom))
            self.assertEqual(paths['MODELS_DIR'], str(models))

    def test_native_bundle_never_depends_on_source_checkout_or_prepared_sibling(self):
        with temporary_directory() as tmp:
            root = Path(tmp) / 'Sillage.app/Contents/Resources'
            source = self.write_paths(root / 'backend/sillage')
            (root / 'backend/vendor').mkdir()
            (root / 'backend/vendor/grammalecte-manifest.json').write_text('{}')
            paths = self.read_paths(source)
            self.assertEqual(paths['RESOURCE_DIR'], str(root / 'Resources'))
            self.assertEqual(paths['DEFAULT_DATA_DIR'], str(root / 'Resources'))
            self.assertEqual(paths['VENDOR_DIR'], str(root / 'backend/vendor'))

    def test_external_corpus_directory_does_not_hide_embedded_guides(self):
        with temporary_directory() as tmp:
            environment = {**os.environ, 'SILLAGE_DATA_DIR': str(tmp)}
            script = ('import sys;sys.path.insert(0,' + repr(str(ROOT / 'engine')) + ');'
                      'from sillage.guides import guides; print(len(guides()["articles"]))')
            result = subprocess.run([sys.executable, '-I', '-c', script], check=True, capture_output=True, text=True, env=environment)
            self.assertEqual(int(result.stdout), 78)

    def test_installed_wheel_uses_its_embedded_resources_or_explicit_data_home(self):
        with temporary_directory() as tmp:
            package = Path(tmp) / 'site-packages/sillage'
            source = self.write_paths(package)
            paths = self.read_paths(source)
            self.assertEqual(paths['RESOURCE_DIR'], str(package / '_bundled/Resources'))
            self.assertEqual(paths['VENDOR_DIR'], str(package / '_bundled/vendor'))
            self.assertEqual(paths['DEFAULT_DATA_DIR'], str(package / '_bundled/Resources'))
            home = Path(tmp) / 'prepared'
            (home / 'Resources').mkdir(parents=True)
            self.assertEqual(self.read_paths(source, {'SILLAGE_DATA_HOME': str(home)})['DEFAULT_DATA_DIR'], str(home / 'Resources'))


    def run_model_resolution(self, package, environment, explicit=None):
        for name in ('paths.py', 'rewrite.py', '__init__.py'):
            shutil.copyfile(ROOT / 'engine/sillage' / name, package / name)
        env = {key: value for key, value in os.environ.items() if not key.startswith('SILLAGE_')}
        env.update(environment)
        code = ('import json,sys;sys.path.insert(0,' + repr(str(package.parent)) + ');'
                'from sillage.rewrite import LocalRewriter,RewriteError; r=LocalRewriter();'
                '\ntry: print(json.dumps({"model":str(r._model(' + repr(explicit) + ')),"profile":r.profile["modelFile"]}))'
                '\nexcept RewriteError as e: print(json.dumps({"error":e.code}))')
        result = subprocess.run([sys.executable, '-I', '-c', code], check=True, capture_output=True, text=True, env=env)
        return json.loads(result.stdout)

    def test_model_home_and_prepared_profile_are_independent_of_corpus_location(self):
        # Exercise fresh imports, as in a real source launch or installed wheel.
        for layout in ('source', 'wheel'):
            with self.subTest(layout=layout), temporary_directory() as tmp:
                base = Path(tmp)
                package = base / ('checkout/engine/sillage' if layout == 'source' else 'site-packages/sillage')
                package.mkdir(parents=True)
                small = package.parents[1] / 'resources' if layout == 'source' else package / '_bundled/Resources'
                small.mkdir(parents=True)
                (small / 'model-profile.json').write_text(json.dumps({'modelFile': 'template.gguf'}))
                home, corpus = base / 'assets', base / 'other/corpus'
                (home / 'Resources').mkdir(parents=True)
                (home / 'Resources/model-profile.json').write_text(json.dumps({'modelFile': 'prepared.gguf'}))
                (home / 'Models').mkdir()
                model = home / 'Models/prepared.gguf'
                model.write_bytes(b'GGUFfixture')
                corpus.mkdir(parents=True)
                env = {'SILLAGE_DATA_HOME': str(home), 'SILLAGE_DATA_DIR': str(corpus)}
                result = self.run_model_resolution(package, env)
                self.assertEqual(result, {'model': str(model), 'profile': 'prepared.gguf'})
                # Explicit invalid selections never fall back to prepared weights.
                self.assertEqual(self.run_model_resolution(package, env, str(base / 'missing.gguf')), {'error':'MODEL_MISSING'})
                self.assertEqual(self.run_model_resolution(package, {**env, 'SILLAGE_MODELS_DIR':str(base / 'missing-models')}), {'error':'MODEL_MISSING'})

    def test_native_bundle_keeps_adjacent_weights_and_ignores_external_profile(self):
        with temporary_directory() as tmp:
            base = Path(tmp)
            resources = base / 'Sillage.app/Contents/Resources'
            package = resources / 'backend/sillage'
            package.mkdir(parents=True)
            (resources / 'Resources').mkdir()
            (resources / 'Resources/model-profile.json').write_text(json.dumps({'modelFile':'bundled.gguf'}))
            (resources / 'Models').mkdir()
            model = resources / 'Models/bundled.gguf'
            model.write_bytes(b'GGUFfixture')
            home, corpus = base / 'assets', base / 'separate/corpus'
            (home / 'Resources').mkdir(parents=True)
            (home / 'Resources/model-profile.json').write_text(json.dumps({'modelFile':'external.gguf'}))
            corpus.mkdir(parents=True)
            env = {'SILLAGE_DATA_HOME':str(home), 'SILLAGE_DATA_DIR':str(corpus)}
            self.assertEqual(self.run_model_resolution(package, env), {'model':str(model), 'profile':'bundled.gguf'})
            # A configured model directory remains an explicit local selection.
            weights = base / 'selected-models'; weights.mkdir()
            selected = weights / 'bundled.gguf'; selected.write_bytes(b'GGUFselected')
            self.assertEqual(self.run_model_resolution(package, {**env, 'SILLAGE_MODELS_DIR':str(weights)}),
                             {'model':str(selected), 'profile':'bundled.gguf'})


if __name__ == '__main__':
    unittest.main()
