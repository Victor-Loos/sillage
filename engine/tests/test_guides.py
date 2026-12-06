import json
from pathlib import Path
import sys
import unittest

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "engine"))
from sillage.guides import guides

REVISION_GUIDES = (
    "passif-et-agent", "negations-combinees", "locutions-nominales",
    "introductions-impersonnelles", "portee-restriction", "references-pronominales",
    "modalisation-certitude", "liens-cause-consequence", "connecteurs-logiques",
    "parallelisme-enumerations", "chaines-complements", "progression-information",
    "consignes-conditions", "quantites-et-generalisation", "ne-expletif", "gerondif-et-agent",
)


class GuideTests(unittest.TestCase):
    def test_original_substantial_articles_and_protocol(self):
        articles = guides()["articles"]
        self.assertGreaterEqual(len(articles), 58)
        self.assertEqual(len({a["id"] for a in articles}), len(articles))
        for article in articles:
            self.assertGreater(len(article["body"].split()), 140, article["id"])
            self.assertGreaterEqual(len(article["examples"]), 3)
            self.assertEqual(set(article), {"id", "title", "category", "summary", "body", "examples"})
        self.assertGreater(sum(len(a["body"].split()) for a in articles), 6500)

    def test_accent_insensitive_multiterm_search_and_rank(self):
        result = guides("PARTICIPE PASSE")["articles"]
        self.assertTrue(result)
        self.assertIn("participe", result[0]["title"].casefold())
        self.assertIn("participe-passe", {a["id"] for a in result})
        self.assertTrue(guides("espace insecable")["articles"])
        self.assertEqual(guides("mot-qui-ne-figure-dans-aucun-article-xyz")["articles"], [])
        self.assertEqual(guides("???")["articles"], [])

    def test_stable_id_lookup_and_no_mutation_of_cache(self):
        article = guides("participe-passe")["articles"]
        self.assertEqual(len(article), 1)
        article[0]["examples"].append("Mutation interdite")
        self.assertNotIn("Mutation interdite", guides("participe-passe")["articles"][0]["examples"])

    def test_engine_guide_ids_resolve(self):
        for guide_id in ("accords", "conjugaison", "espaces-insecables", "concision", "phrases-longues", "repetitions"):
            result = guides(guide_id)["articles"]
            self.assertEqual(len(result), 1, guide_id)
            self.assertEqual(result[0]["id"], guide_id)

    def test_revision_guides_are_original_substantial_and_searchable(self):
        document = json.loads((ROOT / "resources/guides-fr.json").read_text())
        source = {a["id"]: a for a in document["articles"]}
        bodies, examples = set(), set()
        for guide_id in REVISION_GUIDES:
            with self.subTest(guide=guide_id):
                result = guides(guide_id)["articles"]
                self.assertEqual(len(result), 1)
                article = result[0]
                self.assertEqual(article["id"], guide_id)
                self.assertGreaterEqual(len(article["body"].split()), 140)
                self.assertGreaterEqual(len(article["body"].split("\n\n")), 3)
                self.assertGreaterEqual(len(article["examples"]), 3)
                self.assertNotIn(article["body"], bodies)
                bodies.add(article["body"])
                for example in article["examples"]:
                    self.assertGreater(len(example.split()), 5)
                    self.assertNotIn(example, examples)
                    examples.add(example)
                self.assertIn("originaux", source[guide_id]["provenance"])
                self.assertNotIn("provenance", article)  # Public protocol unchanged.
                self.assertNotIn("sourceURLs", article)
        for query, expected in [("NEGATIONS COMBINEES", "negations-combinees"),
                                ("GERONDIF AGENT", "gerondif-et-agent"),
                                ("certitude", "modalisation-certitude"),
                                ("chaines complements", "chaines-complements")]:
            self.assertIn(expected, {a["id"] for a in guides(query)["articles"]})
        for guide_id in ("passif-et-agent", "negations-combinees", "locutions-nominales",
                         "introductions-impersonnelles", "ne-expletif", "gerondif-et-agent"):
            self.assertTrue(source[guide_id]["sourceURLs"], guide_id)
            self.assertTrue(all(url.startswith("https://") for url in source[guide_id]["sourceURLs"]))

    def test_original_42_article_ids_and_aliases_remain_available(self):
        original_ids = """accord-sujet-verbe participe-passe participe-passe-etre
            verbes-pronominaux participe-infinitif infinitif-participe homophones-a-et
            homophones-ce-se homophones-son-on tout-quelque adjectifs-couleur nombres-lettres
            pluriel-composes rectifications-1990 apres-que si-conditionnel imperatif negation
            relatifs-dont construction-verbes espaces-insecables virgule deux-points-point-virgule
            guillemets-citations apostrophe-traits-union majuscules-accents nombres-unites
            abreviations-sigles repetitions phrases-longues voix-passive nominalisations pleonasmes
            paronymes anglicismes redaction-inclusive courriel-professionnel coherence-temps
            relecture-methode accords conjugaison concision""".split()
        self.assertEqual(len(original_ids), 42)
        for guide_id in original_ids:
            with self.subTest(guide=guide_id):
                self.assertEqual(guides(guide_id)["articles"][0]["id"], guide_id)
        self.assertEqual(guides("grammar.participle")["articles"][0]["id"], "participe-passe")

    def test_invalid_queries_and_packaged_guide_fallback(self):
        with self.assertRaises(ValueError):
            guides(42)
        with self.assertRaises(ValueError):
            guides("x" * 513)
        self.assertEqual(guides(data_dir="/nonexistent/lexicon-directory"), guides())
        document = json.loads((ROOT / "resources/guides-fr.json").read_text())
        self.assertEqual(document["license"], "CC BY-SA 4.0")


if __name__ == "__main__":
    unittest.main()
