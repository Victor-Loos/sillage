"""Local structural review prompts against real bundled French morphology."""
from pathlib import Path
import sys
import tempfile
import unicodedata
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from sillage import analysis
from sillage.guides import guides

RULE_GUIDES = {
    'SILLAGE_PASSIVE_CANDIDATE': 'passif-et-agent',
    'SILLAGE_DOUBLE_NEGATIVE': 'negations-combinees',
    'SILLAGE_NOMINAL_CIRCUMLOCUTION': 'locutions-nominales',
    'SILLAGE_IMPERSONAL_INTRO': 'introductions-impersonnelles',
}


def prompts(text, options=None):
    return [i for i in analysis.analyze(text, options)['issues'] if i['ruleID'] in RULE_GUIDES]


def selected(text, issue):
    raw = text.encode('utf-16-le')
    return raw[2 * issue['start']:2 * (issue['start'] + issue['length'])].decode('utf-16-le')


class RevisionPatternTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        if not analysis.engine_status()['available']:
            raise AssertionError('Tests require the real bundled Grammalecte dictionary.')

    def test_passive_tenses_agreements_and_irregular_participles(self):
        for text, phrase in [
            ('La décision est validée.', 'est validée'),
            ('Les lettres ont été envoyées hier.', 'ont été envoyées'),
            ('Le texte sera rédigé demain.', 'sera rédigé'),
            ('Les déléguées ont été élues.', 'ont été élues'),
            ('Le dossier a été pris par le secrétariat.', 'a été pris'),
            ('La statue fut sculptée par une artiste locale.', 'fut sculptée'),
            ('Les pierres sont récemment taillées par un artisan.', 'sont récemment taillées'),
            ('Nous sommes envoyés à Lyon.', 'sommes envoyés'),
            ('Vous êtes reçue demain.', 'êtes reçue'),
            ('Ce rapport doit être publié demain.', 'être publié'),
        ]:
            with self.subTest(text=text):
                found = prompts(text)
                self.assertEqual([i['ruleID'] for i in found], ['SILLAGE_PASSIVE_CANDIDATE'])
                self.assertEqual(selected(text, found[0]), phrase)

    def test_adjectives_active_compounds_and_reflexives_are_not_passives(self):
        for text in [
            'Les filles sont arrivées.', 'Elle est partie par le train du matin.',
            'Elles sont descendues par le sentier.', 'Il est monté par l’escalier.',
            'Les enfants sont restés calmes.', 'Elle est née en mai.',
            'Le promeneur est tombé.', 'Le colis a disparu.',
            'La chercheuse a publié son rapport.', 'Nous avons envoyé les lettres.',
            'La salle est grande.', 'Le ciel est bleu.', 'Le rideau est orangé.',
            'Elle est fatiguée par le trajet.', 'La porte est ouverte.',
            'La porte a été fermée.', 'Ils sont intéressés par la musique.',
            'Elles se sont envoyées des lettres.', 'Nous nous sommes envoyés des lettres.',
            'Je me suis pris les pieds dans le tapis.',
            'Le plan est zébulé par le bureau.',
        ]:
            with self.subTest(text=text):
                self.assertEqual(prompts(text), [])

    def test_double_negatives_prompt_without_interpreting_them(self):
        for text in [
            'Il n’est pas impossible de réussir.',
            "Cette mesure n'est pas sans intérêt.",
            'Nous ne sommes vraiment pas sans ressources.',
            'Je ne peux pas ne pas répondre.',
            'Il ne peut pas ne jamais revenir.',
            'Cette démarche n’est pas inutile.',
        ]:
            with self.subTest(text=text):
                self.assertEqual([i['ruleID'] for i in prompts(text)], ['SILLAGE_DOUBLE_NEGATIVE'])

    def test_ordinary_negation_restriction_expletive_and_prefixes_are_not_flagged(self):
        for text in [
            'Je ne réponds pas.', 'Je ne vois personne.', 'Il ne vient jamais.',
            'Ni Léa ni Paul ne répondent.', 'Il ne reste que trois places.',
            'Il vient sans voiture.', 'Avant qu’il ne parte, appelez-le.',
            'Je crains qu’il ne parte.', 'Elle est indépendante.',
            'Il ne dit pas : sans doute.', 'Il ne vient pas. Sans lui, nous attendons.',
            'Il ne vient pas\nsans son vélo.',
        ]:
            with self.subTest(text=text):
                self.assertEqual(prompts(text), [])

    def test_nominal_circumlocutions_and_no_generic_suffix_matching(self):
        for text in [
            'Nous procédons à une vérification des accès.',
            'Elle a effectué une analyse du terrain.',
            'Il faut réaliser une évaluation.',
            'Le service assure la mise en œuvre du projet.',
            'Ce dossier fait l’objet d’une analyse.',
        ]:
            with self.subTest(text=text):
                self.assertEqual([i['ruleID'] for i in prompts(text)], ['SILLAGE_NOMINAL_CIRCUMLOCUTION'])
        for text in ['La vérification est terminée.', 'La maison borde la station.',
                     'Nous analysons le terrain.', 'Elle réalise une sculpture.',
                     'Il procède avec prudence.', 'Il fait la cuisine.']:
            with self.subTest(text=text):
                self.assertEqual(prompts(text), [])

    def test_impersonal_introductions_require_the_complete_construction(self):
        for text in ['Il est à noter que les places sont limitées.',
                     'Il convient de rappeler que les travaux continuent.',
                     'Il importe de souligner que la date reste provisoire.']:
            with self.subTest(text=text):
                self.assertEqual([i['ruleID'] for i in prompts(text)], ['SILLAGE_IMPERSONAL_INTRO'])
        for text in ['Il est grand.', 'Il pleut.', 'Il faut lire le contrat.',
                     'Il convient à tout le monde.', 'Il rappelle que le train arrive.',
                     'Il est à noter sur la liste.', 'Elle est à noter sur la liste.']:
            with self.subTest(text=text):
                self.assertEqual(prompts(text), [])

    def test_precise_original_utf16_ranges_with_decomposed_accents_and_emoji(self):
        phrases = ['est rédigée', 'n’est pas sans', 'procédons à une évaluation', 'Il est à noter que']
        texts = ['La note est rédigée.', 'Ce choix n’est pas sans intérêt.',
                 'Nous procédons à une évaluation.', 'Il est à noter que tout continue.']
        for text, phrase in zip(texts, phrases):
            with self.subTest(text=text):
                original = '👩🏽‍💻 Café\r\n' + unicodedata.normalize('NFD', text)
                found = prompts(original)
                self.assertEqual(len(found), 1)
                self.assertEqual(selected(original, found[0]), unicodedata.normalize('NFD', phrase))
                self.assertEqual(found, prompts(original))  # Stable IDs on identical source.

    def test_prompts_are_advisory_with_resolvable_guides(self):
        text = ('La lettre est envoyée. Ce n’est pas impossible. Nous procédons à une analyse. '
                'Il est à noter que le bureau reste disponible.')
        found = prompts(text)
        self.assertEqual({i['ruleID'] for i in found}, set(RULE_GUIDES))
        for issue in found:
            self.assertEqual(issue['category'], 'style')
            self.assertEqual(issue['severity'], 'info')
            self.assertEqual(issue['source'], 'Sillage')
            self.assertEqual(issue['suggestions'], [])
            self.assertTrue(issue['explanation'])
            self.assertEqual(issue['guideID'], RULE_GUIDES[issue['ruleID']])
            self.assertEqual(guides(issue['guideID'])['articles'][0]['id'], issue['guideID'])

    def test_option_switches_ignored_rules_qualified_names_and_no_leak(self):
        text = ('La lettre est envoyée. Il n’est pas impossible de venir. '
                'Nous procédons à une analyse. Il est à noter que tout continue.')
        original = prompts(text)
        self.assertEqual(len(original), 4)
        self.assertEqual(prompts(text, {'checkStyle': False}), [])
        self.assertEqual(prompts(text, {'checkTypography': False}), original)
        for rule in RULE_GUIDES:
            for ignored in [rule, 'Sillage:' + rule]:
                with self.subTest(ignored=ignored):
                    found = prompts(text, {'ignoredRules': [ignored]})
                    self.assertEqual({i['ruleID'] for i in found}, set(RULE_GUIDES) - {rule})
        self.assertEqual(prompts(text, {'ignoredRules': list(RULE_GUIDES)}), [])
        self.assertEqual(prompts(text), original)
        self.assertEqual(prompts(text, {'reform1990': True}), original)
        self.assertEqual(prompts(text, {'reform1990': False}), original)

    def test_missing_morphology_disables_passive_only(self):
        with tempfile.TemporaryDirectory() as directory:
            missing = analysis.GrammalecteEngine(directory)
        text = 'La lettre est envoyée. Il n’est pas impossible de venir.'
        with patch.object(analysis, 'get_engine', return_value=missing):
            result = analysis.analyze(text)
        self.assertFalse(result['engine']['available'])
        self.assertEqual([i['ruleID'] for i in result['issues'] if i['ruleID'] in RULE_GUIDES],
                         ['SILLAGE_DOUBLE_NEGATIVE'])
        self.assertFalse(any(i['category'] in {'grammar', 'spelling'} for i in result['issues']))

    def test_dictionary_failure_preserves_grammar_and_other_prompts(self):
        engine = analysis.get_engine()
        # Exercise only the revision layer: ordinary grammar still has its own
        # independent engine path, tested by test_analysis.py.
        with patch.object(engine.checker.oSpellChecker, 'getMorph', side_effect=RuntimeError('test')):
            with self.assertLogs(analysis.LOGGER, level='ERROR'):
                found = analysis._revision_findings('La lettre est envoyée. Il n’est pas impossible.',
                    analysis.utf16_offsets('La lettre est envoyée. Il n’est pas impossible.'),
                    engine, analysis.validate_options(None))
        self.assertEqual([i['ruleID'] for i in found], ['SILLAGE_DOUBLE_NEGATIVE'])


if __name__ == '__main__':
    unittest.main()
