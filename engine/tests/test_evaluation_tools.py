"""A failed local inference must not make a successful acceptance command."""
import contextlib
import importlib.util
import io
import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[2]


def load(name):
    spec = importlib.util.spec_from_file_location(name.replace('-', '_'), ROOT / 'tools' / (name + '.py'))
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


class EvaluationToolsTests(unittest.TestCase):
    def invoke(self, module, args):
        with patch.object(module.sys, 'argv', ['evaluation', *args]), patch.object(module, 'install_shutdown_handlers'), contextlib.redirect_stdout(io.StringIO()):
            return module.main()

    def test_rewrite_error_and_literal_failure_return_failure_with_report(self):
        module = load('evaluate-model')
        with tempfile.TemporaryDirectory() as temporary, patch.object(module, 'LocalRewriter') as factory:
            output = Path(temporary) / 'report.json'
            factory.return_value.status.return_value = {'available': True}
            for behavior in [RuntimeError('fixture timeout'), {'text': 'Texte qui oublie les données.'}]:
                if isinstance(behavior, Exception):
                    factory.return_value.rewrite.side_effect = behavior
                else:
                    factory.return_value.rewrite.side_effect = None
                    factory.return_value.rewrite.return_value = behavior
                self.assertEqual(self.invoke(module, ['--output', str(output)]), 1)
                report = json.loads(output.read_text())
                self.assertTrue(any(not item['automatedChecksPassed'] for item in report['cases']))

    def test_syntax_unavailable_bad_ranges_and_meaning_errors_fail_automated_checks(self):
        module = load('evaluate-deep-analysis')
        with tempfile.TemporaryDirectory() as temporary:
            output = Path(temporary) / 'report.json'
            with patch.object(module, 'analyze_syntax', return_value={'available': False, 'sentences': []}):
                self.assertEqual(self.invoke(module, ['--case', 'sujet-objet', '--output', str(output)]), 1)
                self.assertFalse(json.loads(output.read_text())['syntax'][0]['automatedChecksPassed'])
            with patch.object(module, 'LocalRewriter') as factory, patch.object(module, 'review_text', side_effect=RuntimeError('fixture timeout')):
                factory.return_value.status.return_value = {'available': True}
                factory.return_value.profile = {}
                self.assertEqual(self.invoke(module, ['--skip-syntax', '--with-meaning', '--case', 'contradiction', '--output', str(output)]), 1)
                self.assertFalse(json.loads(output.read_text())['meaning'][0]['automatedChecksPassed'])
        self.assertFalse(module.source_ranges_valid('x', {'sentences': [{'start': None, 'length': None, 'tokens': []}]}))
        self.assertFalse(module.source_ranges_valid('x', {'sentences': [{'start': 0, 'length': 1, 'text': 'x', 'tokens': [{'start': 0, 'length': None}]}]}))

    def test_successful_automated_checks_return_zero_without_certifying_quality(self):
        rewrite = load('evaluate-model')
        deep = load('evaluate-deep-analysis')
        with tempfile.TemporaryDirectory() as temporary:
            output = Path(temporary) / 'report.json'
            with patch.object(rewrite, 'LocalRewriter') as factory:
                factory.return_value.status.return_value = {'available': True}
                factory.return_value.rewrite.side_effect = lambda text, mode: {'text': text}
                self.assertEqual(self.invoke(rewrite, ['--output', str(output)]), 0)
                report = json.loads(output.read_text())
                self.assertTrue(all(item['automatedChecksPassed'] and item['humanAssessment'] is None for item in report['cases']))
            with patch.object(deep, 'LocalRewriter') as factory, patch.object(deep, 'review_text', return_value={'observations': [], 'local': True}):
                factory.return_value.status.return_value = {'available': True}
                factory.return_value.profile = {}
                self.assertEqual(self.invoke(deep, ['--skip-syntax', '--with-meaning', '--case', 'contradiction', '--output', str(output)]), 0)
                item = json.loads(output.read_text())['meaning'][0]
                self.assertTrue(item['automatedChecksPassed'])
                self.assertIsNone(item['humanAssessment'])

    def test_unknown_cases_are_rejected_before_model_loading(self):
        for name, args in [('evaluate-model', []), ('evaluate-deep-analysis', []),
                           ('evaluate-deep-analysis', ['--skip-syntax', '--with-meaning'])]:
            module = load(name)
            with patch.object(module, 'LocalRewriter') as factory, contextlib.redirect_stderr(io.StringIO()):
                with self.assertRaises(SystemExit) as error:
                    self.invoke(module, [*args, '--case', 'does-not-exist'])
                self.assertEqual(error.exception.code, 2)
                factory.assert_not_called()


if __name__ == '__main__':
    unittest.main()
