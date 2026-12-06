"""Exercise the packaging script with tiny fixtures, never native inference."""
import json
import os
from pathlib import Path
import subprocess
import shutil
import sys
import tempfile
import textwrap
import unittest


ROOT = Path(__file__).resolve().parents[3]
APP = ROOT / "apps/macos"
sys.path.insert(0, str(ROOT / "engine/tests"))
from test_corpus_validation import build_corpora


class MacOSBuildTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix='sillage build ')
        self.addCleanup(self.temp.cleanup)
        # macOS keeps temporary directories under the symlinked /var, while the
        # scripts report the physical path they reached. Comparing both sides
        # only works once the fixture root is resolved.
        self.root = Path(self.temp.name).resolve()
        self.log = self.root / 'commands.jsonl'
        self.bin = self.root / 'commands'
        self.bin.mkdir()
        self.write('apps/macos/tools/build-macos.sh', (APP / 'tools/build-macos.sh').read_text())
        self.write('apps/macos/Package.swift', '// fixture')
        self.write('tools/prepare-llama.sh', '#!/bin/bash\nexit 0\n')
        self.assets = self.root / 'external assets'
        self.assets.mkdir()
        build_corpora(self.assets / 'Resources')
        shutil.copytree(ROOT / 'engine/sillage', self.root / 'engine/sillage',
                        ignore=shutil.ignore_patterns('__pycache__', '_bundled'))
        shutil.copy2(ROOT / 'tools/verify-corpora.py', self.root / 'tools/verify-corpora.py')
        for name in ('lexicon', 'usage', 'explorer'):
            target = self.assets / 'Resources' / (name + '.sqlite3')
            target.parent.mkdir(parents=True, exist_ok=True)
            alias = self.root / 'overridden data' / (name + '.sqlite3')
            alias.parent.mkdir(parents=True, exist_ok=True)
            alias.symlink_to(target)
        self.write('apps/macos/Resources/Info.plist', 'fixture')
        self.write('resources/Syntax/stale-model', 'must not ship')
        self.write('engine/sillage/server.py', '# fixture')
        self.write('engine/vendor/fixture.txt', 'pinned shared vendor')
        self.write('apps/server/sillage_server/web/forbidden.txt', 'must never ship')
        self.write('resources/guides-fr.json', 'shared guides')
        self.write('docs/fixture.txt', 'fixture')
        self.write('apps/macos/docs/fixture.txt', 'native documentation')
        for name in ('LICENSE', 'COPYING'):
            self.write(name, 'fixture')
        self.write('build-bin/Sillage', 'fake Mach-O')
        self.write('apps/macos/dist/Sillage.app/previous-build', 'preserve until success')
        for profile in ('balanced', 'accurate'):
            self.write('external assets/.cache/syntax/models/' + profile + '/weights', profile)
        preparer = self.python_script('''
            import json, os, sys
            from pathlib import Path
            with open(os.environ['BUILD_TEST_LOG'], 'a') as stream:
                stream.write(json.dumps(sys.argv) + '\\n')
            if ('prepare-syntax.py' in sys.argv[0] and
                    os.environ.get('BUILD_TEST_RECEIPT_FAIL') == sys.argv[sys.argv.index('--profile') + 1]):
                raise SystemExit(1)
        ''')
        for script in ('prepare-engine.py', 'prepare-syntax.py'):
            self.write('tools/' + script, preparer)
        self.write('apps/macos/tools/prepare-python.py', preparer)
        embedded = self.python_script('''
            import json, os, sys
            from pathlib import Path
            resources = Path(sys.argv[0]).resolve().parents[2]
            assert (resources / 'python/lib/python3.12/site-packages/native.so').is_file()
            request = json.loads(sys.argv[sys.argv.index('--request') + 1])
            with open(os.environ['BUILD_TEST_LOG'], 'a') as stream:
                stream.write(json.dumps(['bundled-python', request]) + '\\n')
            if request['op'] == 'status':
                result = {'engine': {'available': True}, 'lexicon': {'entries': 1},
                          'rewrite': {'available': True, 'model': str(resources / 'Models/model.gguf')}}
            else:
                profile = request['params']['profile']
                assert (resources / 'Resources/Syntax/models' / profile / 'weights').is_file()
                model = {'balanced': 'fr_core_news_md-3.8.0', 'accurate': 'fr_dep_news_trf-3.8.0'}[profile]
                if os.environ.get('BUILD_TEST_WRONG_MODEL'):
                    model = 'fr_core_news_md-3.8.0'
                result = {'available': True, 'engine': 'spaCy 3.8.7', 'model': model,
                          'sentences': [{'tokens': [{'relation': 'ROOT'}]}]}
            print(json.dumps({'id': request['id'], 'result': result}))
        ''')
        for arch in ('arm64', 'x86_64'):
            self.write('external assets/tools/runtime/' + arch + '/python/bin/python3', embedded, executable=True)
            self.write('external assets/tools/runtime/' + arch + '/python/lib/python3.12/site-packages/native.so', 'fake Mach-O')
            self.write('external assets/tools/runtime/' + arch + '/python/lib/python3.12/site-packages/runtime-marker', 'complete site packages')
        command = self.python_script('''
            import json, os, sys
            from pathlib import Path
            name = Path(sys.argv[0]).name
            args = sys.argv[1:]
            with open(os.environ['BUILD_TEST_LOG'], 'a') as stream:
                stream.write(json.dumps([name, *args]) + '\\n')
            if name == 'uname':
                print('Darwin' if args == ['-s'] else os.environ.get('BUILD_TEST_ARCH', 'arm64'))
            elif name == 'swift' and '--show-bin-path' in args:
                print(Path.cwd() / 'build-bin')
            elif name == 'iconutil':
                Path(args[args.index('-o') + 1]).write_text('fixture')
            elif name == 'file':
                if os.environ.get('BUILD_TEST_FILE_FAIL'):
                    raise SystemExit(70)
                print('Mach-O 64-bit' if Path(args[-1]).name in {'Sillage', 'python3', 'native.so'} else 'text')
            elif name == 'lipo' and os.environ.get('BUILD_TEST_BAD_ARCH') and args[-1].endswith('native.so'):
                raise SystemExit(1)
            elif name == 'mv':
                failure = os.environ.get('BUILD_TEST_PUBLISH_FAIL')
                if ((failure == 'app' and args[-1] == str(Path.cwd() / 'apps/macos/dist/Sillage.app') and args[0].endswith('/Sillage.app')) or
                        (failure == 'llama' and args[-1] == str(Path.cwd() / 'external assets/tools/runtime/llama/arm64') and args[0].endswith('/runtime'))):
                    raise SystemExit(71)
                import subprocess
                raise SystemExit(subprocess.call(['/bin/mv', *args]))
            elif name == 'otool':
                if os.environ.get('BUILD_TEST_OTOOL_FAIL'):
                    raise SystemExit(72)
                if '-L' in args:
                    print(args[-1] + ':')
                    print('    /System/Library/Frameworks/Metal.framework/Versions/A/Metal (compatibility version 1.0.0)')
                elif not os.environ.get('BUILD_TEST_NO_KERNELS'):
                    print('sectname __ggml_metallib')
            elif name == 'find':
                if os.environ.get('BUILD_TEST_FIND_FAIL'):
                    raise SystemExit(73)
                import subprocess
                raise SystemExit(subprocess.call(['/usr/bin/find', *args]))
            elif name == 'cp':
                if os.environ.get('BUILD_TEST_CORRUPT_COPIED_CORPUS') and args[-1].endswith('/Resources/Resources/usage.sqlite3'):
                    Path(args[-1]).write_bytes(b'corrupted during copy')
                    raise SystemExit(0)
                if os.environ.get('BUILD_TEST_COPY_FAIL'):
                    raise SystemExit(74)
                import subprocess
                raise SystemExit(subprocess.call(['/bin/cp', *args]))
            elif name == 'sysctl':
                print('2')
        ''')
        self.write('commands/driver', command, executable=True)
        for name in ('uname', 'swift', 'iconutil', 'file', 'lipo', 'codesign', 'mv', 'otool', 'find', 'cp', 'sysctl', 'git', 'cmake'):
            (self.bin / name).symlink_to('driver')
        self.environment = {key: value for key, value in os.environ.items() if not key.startswith('SILLAGE_')}
        self.environment.update(PATH=str(self.bin) + os.pathsep + os.environ['PATH'],
                                BUILD_TEST_LOG=str(self.log), SILLAGE_BUILD_PYTHON=sys.executable,
                                SILLAGE_INCLUDE_MODEL='0', SILLAGE_DATA_HOME=str(self.assets),
                                SILLAGE_DATA_DIR=str(self.root / 'overridden data'))

    def write(self, name, contents, executable=False):
        path = self.root / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(contents)
        if executable:
            path.chmod(0o755)

    @staticmethod
    def python_script(contents):
        return '#!' + sys.executable + '\n' + textwrap.dedent(contents)

    def run_build(self, **environment):
        return subprocess.run(['bash', str(self.root / 'apps/macos/tools/build-macos.sh')], cwd=self.root,
                              env={**self.environment, **environment}, capture_output=True,
                              text=True, timeout=30)

    def commands(self):
        return [json.loads(line) for line in self.log.read_text().splitlines()] if self.log.exists() else []

    def assert_previous_preserved(self, result):
        self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertTrue((self.root / 'apps/macos/dist/Sillage.app/previous-build').is_file())
        self.assertFalse(list((self.root / 'apps/macos/dist').glob('.Sillage-build.*')))

    def test_architecture_defaults_models_receipts_signing_and_complete_runtime(self):
        for arch, profiles in (('arm64', ['balanced', 'accurate']), ('x86_64', ['balanced'])):
            with self.subTest(arch=arch):
                self.log.unlink(missing_ok=True)
                result = self.run_build(BUILD_TEST_ARCH=arch)
                self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
                resources = self.root / 'apps/macos/dist/Sillage.app/Contents/Resources'
                syntax = resources / 'Resources/Syntax'
                self.assertEqual(json.loads((syntax / 'prepared.json').read_text()),
                                 {'defaultProfile': profiles[-1], 'profiles': profiles})
                self.assertEqual(sorted(p.name for p in (syntax / 'models').iterdir()), sorted(profiles))
                self.assertFalse((syntax / 'stale-model').exists())
                self.assertTrue((resources / 'python/lib/python3.12/site-packages/runtime-marker').is_file())
                commands = self.commands()
                engine_checks = [c for c in commands if c[0].endswith('prepare-engine.py')]
                self.assertEqual(len(engine_checks), 1)
                self.assertIn('--verify', engine_checks[0])
                receipts = [c for c in commands if c[0].endswith('prepare-syntax.py')]
                self.assertEqual([c[c.index('--profile') + 1] for c in receipts], profiles)
                self.assertTrue(all('--verify' in c and c[c.index('--arch') + 1] == arch for c in receipts))
                signed = [c[-1] for c in commands if c[0] == 'codesign' and '--force' in c]
                self.assertTrue(any(p.endswith('native.so') for p in signed))
                self.assertTrue(any(p.endswith('/bin/python3') for p in signed))
                self.assertTrue(all(c[2] == arch for c in commands if c[0] == 'lipo'))
                smoke = [c[1]['params']['profile'] for c in commands if c[0] == 'bundled-python' and c[1]['op'] == 'syntax']
                self.assertEqual(smoke, profiles)
                self.assertFalse((self.root / 'apps/macos/dist/Sillage.app/previous-build').exists())

    def test_explicit_balanced_and_syntax_opt_out(self):
        result = self.run_build(SILLAGE_SYNTAX_PROFILE='balanced')
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        syntax = self.root / 'apps/macos/dist/Sillage.app/Contents/Resources/Resources/Syntax'
        self.assertEqual(json.loads((syntax / 'prepared.json').read_text())['profiles'], ['balanced'])
        self.log.unlink()
        result = self.run_build(SILLAGE_INCLUDE_SYNTAX='0')
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertFalse(syntax.exists())
        self.assertFalse(any(c[0].endswith('prepare-syntax.py') for c in self.commands()))
        self.assertFalse(any(c[0] == 'bundled-python' and c[1]['op'] == 'syntax' for c in self.commands()))

    def test_intel_accurate_is_rejected_before_preparation(self):
        result = self.run_build(BUILD_TEST_ARCH='x86_64', SILLAGE_SYNTAX_PROFILE='accurate')
        self.assert_previous_preserved(result)
        self.assertFalse(any(c[0].endswith('.py') for c in self.commands()))

    def test_wrong_profile_receipt_failure_and_bad_native_binary_never_publish(self):
        for environment in ({'BUILD_TEST_WRONG_MODEL': '1'}, {'BUILD_TEST_RECEIPT_FAIL': 'accurate'},
                            {'BUILD_TEST_BAD_ARCH': '1'}, {'BUILD_TEST_FILE_FAIL': '1'}):
            with self.subTest(environment=environment):
                self.assert_previous_preserved(self.run_build(**environment))

    def test_failed_final_publication_restores_the_previous_app(self):
        self.assert_previous_preserved(self.run_build(BUILD_TEST_PUBLISH_FAIL='app'))

    def test_shared_engine_and_external_symlinks_are_materialized_without_server(self):
        result = self.run_build(SILLAGE_INCLUDE_SYNTAX='0')
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        resources = self.root / 'apps/macos/dist/Sillage.app/Contents/Resources'
        self.assertEqual((resources / 'backend/sillage/server.py').read_text(), '# fixture')
        self.assertEqual((resources / 'backend/vendor/fixture.txt').read_text(), 'pinned shared vendor')
        self.assertFalse((resources / 'apps').exists())
        self.assertFalse(list(resources.rglob('forbidden.txt')))
        for corpus in ('lexicon', 'usage', 'explorer'):
            target = resources / 'Resources' / (corpus + '.sqlite3')
            self.assertEqual(target.read_bytes(), (self.assets / 'Resources' / (corpus + '.sqlite3')).read_bytes())
            self.assertFalse(target.is_symlink())
        self.assertFalse([p for p in resources.rglob('*') if p.is_symlink()])
        runtime_checks = [c for c in self.commands() if c[0].endswith('prepare-python.py')]
        self.assertTrue(runtime_checks and all('--verify' in command for command in runtime_checks))
        shared_checks = [c for c in self.commands() if c[0] in ('swift',)]
        self.assertTrue(all('--package-path' in c for c in shared_checks if c[1] in ('test', 'build')))

    def test_optional_local_model_comes_from_external_assets_with_its_notices(self):
        self.write('resources/model-profile.json', json.dumps({'modelFile':'different-template.gguf'}))
        self.write('external assets/Resources/model-profile.json', json.dumps({'modelFile':'model.gguf'}))
        self.write('external assets/Models/model-manifest.json', json.dumps({'variant':'fixture','files':{'model.gguf':{}}}))
        for name in ('model.gguf', 'README.upstream.md', 'LICENSE-2.0.txt', 'NOTICE.txt'):
            self.write('external assets/Models/' + name, 'external ' + name)
        for name in ('LICENSE', 'SOURCE.txt'):
            self.write('external assets/tools/runtime/llama/arm64/' + name, 'runtime provenance')
        self.write('external assets/tools/runtime/llama/arm64/bin/llama-server', 'fixture runtime', executable=True)
        self.write('tools/prepare-model.py', self.python_script("""
            import json, os, sys
            with open(os.environ['BUILD_TEST_LOG'], 'a') as stream:
                stream.write(json.dumps(sys.argv) + '\\n')
            assert '--verify' in sys.argv
        """))
        result = self.run_build(SILLAGE_INCLUDE_MODEL='1', SILLAGE_INCLUDE_SYNTAX='0')
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        resources = self.root / 'apps/macos/dist/Sillage.app/Contents/Resources'
        self.assertEqual((resources / 'Models/model.gguf').read_text(), 'external model.gguf')
        self.assertEqual(json.loads((resources / 'Resources/model-profile.json').read_text())['modelFile'], 'model.gguf')
        self.assertTrue((resources / 'Models/LICENSE-2.0.txt').is_file())
        self.assertTrue((resources / 'Resources/bin/LICENSE-llama.txt').is_file())
        self.assertTrue((resources / 'Resources/bin/llama-server').is_file())
        self.assertFalse([p for p in resources.rglob('*') if p.is_symlink()])

    def test_missing_external_corpus_fails_without_download_or_publication(self):
        result = self.run_build(SILLAGE_DATA_DIR=str(self.root / 'absent'))
        self.assert_previous_preserved(result)
        self.assertFalse(any(c[0].endswith('prepare-python.py') for c in self.commands()))

    def test_corrupt_or_wrong_provenance_indexes_fail_before_build(self):
        for corpus in ('usage', 'explorer'):
            path = self.assets / 'Resources' / (corpus + '.sqlite3')
            good = path.read_bytes()
            for corrupt in (True, False):
                with self.subTest(corpus=corpus, corrupt=corrupt):
                    self.log.unlink(missing_ok=True)
                    if corrupt:
                        path.write_bytes(b'not an SQLite index')
                    else:
                        import sqlite3
                        with sqlite3.connect(path) as db:
                            db.execute("UPDATE metadata SET value=? WHERE key='lexicon_fingerprint'", (json.dumps('0' * 64),))
                    self.assert_previous_preserved(self.run_build())
                    self.assertFalse(any(c[0].endswith('prepare-python.py') for c in self.commands()))
                    self.assertFalse(any(c[0] == 'swift' for c in self.commands()))
                    path.write_bytes(good)

    def test_corruption_during_copy_cannot_replace_previous_bundle(self):
        result = self.run_build(BUILD_TEST_CORRUPT_COPIED_CORPUS='1')
        self.assert_previous_preserved(result)
        self.assertIn('usage.sqlite3', result.stderr)
        self.assertFalse(any(c[0] == 'codesign' for c in self.commands()))

    def test_script_runs_from_an_unrelated_working_directory(self):
        elsewhere = self.root / 'elsewhere'
        elsewhere.mkdir()
        result = subprocess.run(['bash', str(self.root / 'apps/macos/tools/build-macos.sh')], cwd=elsewhere,
                                env=self.environment, capture_output=True, text=True, timeout=30)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)


    def test_build_entrypoint_through_old_folder_alias_resolves_real_repo(self):
        alias = self.root / 'native-alias'
        alias.symlink_to(self.root / 'apps/macos', target_is_directory=True)
        result = subprocess.run(['bash', str(alias / 'tools/build-macos.sh')], cwd=self.root.parent,
                                env=self.environment, capture_output=True, text=True, timeout=30)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertTrue((self.root / 'apps/macos/dist/Sillage.app/Contents/Resources/backend/sillage/server.py').is_file())

    def prepare_llama_fixture(self):
        self.write('tools/prepare-llama.sh', (ROOT / 'tools/prepare-llama.sh').read_text())
        (self.assets / '.cache/llama.cpp/.git').mkdir(parents=True)
        self.write('external assets/.cache/llama.cpp/LICENSE', 'upstream license')
        self.write('external assets/.cache/llama.cpp/ggml/LICENSE', 'dependency license')
        self.write('external assets/.cache/llama.cpp/build-arm64/bin/llama-server', 'new runtime', executable=True)
        self.write('external assets/tools/runtime/llama/arm64/bin/llama-server', 'previous runtime', executable=True)

    def run_llama_preparation(self, **environment):
        return subprocess.run(['bash', 'tools/prepare-llama.sh'], cwd=self.root,
                              env={**self.environment, **environment}, text=True,
                              capture_output=True, timeout=15)

    def test_llama_preparation_checks_dependencies_and_publishes_complete_runtime(self):
        self.prepare_llama_fixture()
        result = self.run_llama_preparation()
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        runtime = self.assets / 'tools/runtime/llama/arm64'
        self.assertEqual((runtime / 'bin/llama-server').read_text(), 'new runtime')
        self.assertEqual((runtime / 'licenses/ggml/LICENSE').read_text(), 'dependency license')
        self.assertIn('620d2225', (runtime / 'SOURCE.txt').read_text())
        self.assertFalse(list(runtime.parent.glob('.prepare-*')))

    def test_llama_failures_preserve_the_previous_runtime(self):
        self.prepare_llama_fixture()
        for failure in ({'BUILD_TEST_OTOOL_FAIL': '1'}, {'BUILD_TEST_FIND_FAIL': '1'},
                        {'BUILD_TEST_COPY_FAIL': '1'}, {'BUILD_TEST_PUBLISH_FAIL': 'llama'},
                        {'BUILD_TEST_NO_KERNELS': '1'}):
            with self.subTest(failure=failure):
                result = self.run_llama_preparation(**failure)
                self.assertNotEqual(result.returncode, 0)
                runtime = self.assets / 'tools/runtime/llama/arm64'
                self.assertEqual((runtime / 'bin/llama-server').read_text(), 'previous runtime')
                self.assertFalse(list(runtime.parent.glob('.prepare-*')))


if __name__ == '__main__':
    unittest.main()
