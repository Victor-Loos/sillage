# Exploration lexicale et histoire documentée

Le module complémentaire reste local et facultatif. Il ne modifie pas les huit
modes de `search`. Les deux nouvelles opérations utilisent un index SQLite
supplémentaire, ouvert en lecture seule, lié à l’empreinte du lexique courant.
L’histoire reste consultable depuis les notices originales lorsque cet index est
absent ; les fréquences ne sont alors pas disponibles.

## Sources et référence fonctionnelle

Le [guide officiel Antidote, recherche par critères](https://www.antidote.info/fr/documentation/guide-utilisation/les-dictionnaires/recherche/la-recherche-par-criteres)
sert de référence pour la combinaison de critères de mot, catégorie, définition,
longueur, syllabes, fréquence et registre. Aucun contenu lexical propriétaire
n’est repris. Sillage n’annonce pas la parité : les connotations, proverbes,
données encyclopédiques et langues d’origine ne sont pas inférés.

Les données proviennent des notices françaises originales Wiktextract/Kaikki
déjà conservées dans `lexicon.sqlite3`, et de
[Lexique 3.83, publication OpenLexicon](https://openlexicon.fr/datasets-info/Lexique383/README-Lexique.html).
Le [manuel des auteurs](https://openlexicon.fr/datasets-info/Lexique383/Manuel_Lexique.3.pdf)
décrit les champs phonologiques, les lemmes, la syllabation et les fréquences par
million d’occurrences des livres et sous-titres. Les champs utilisés sont
`freqlivres`, `freqfilms2`, `freqlemlivres`, `freqlemfilms2`, `phon`, `lemme`,
`cgram`, `nbsyll`, `genre` et `nombre`.

Attribution : contributeurs du Wiktionnaire francophone ; extraction
Kaikki/Wiktextract (Tatu Ylonen et contributeurs) ; Lexique, Boris New,
Christophe Pallier et collaborateurs. La notice OpenLexicon versionnée de
Lexique383 annonce **CC BY-SA 4.0**, malgré un bandeau générique différent sur
lexique.org. Le manifeste conserve cette distinction, les liens de licence,
les publications, URL et SHA-256. La source TSV officielle téléchargée comporte
25 850 780 octets ; SHA-256 :
`637ba37a767a66679c48371d673ece50cbf541b49a4e40e598963d4f3fbce52b`.
Les copies de la documentation utilisées sont également identifiées dans le
manifeste. Conserver les attributions et le partage dans les mêmes conditions
lors de la redistribution des données transformées.

## Préparation et fichiers

```sh
python3 tools/prepare-lexical-explorer.py
python3 tools/prepare-lexical-explorer.py --verify
python3 -m unittest discover -s engine/tests -p test_lexical_explorer.py -v
```

Le premier appel télécharge exclusivement le TSV épinglé, s’il est absent,
dans `.cache/explorer/Lexique383.tsv`. Un fichier existant dont l’empreinte
diffère est refusé. Les payloads Wiktionnaire sont décompressés en flux depuis
la base préparée, une notice à la fois. L’original reste intact. La base
temporaire et ses index sont terminés et vérifiés avant `os.replace` atomique.
Un échec conserve la base publiée. Les entrées sont traitées dans l’ordre de
leurs identifiants, sans date de construction injectée dans le SQLite.
Le rapport contient séparément la durée mesurée ; il n’est pas bit à bit stable.
La reproductibilité des octets du SQLite est testée dans le même environnement
Python/SQLite ; un changement de version SQLite peut modifier la représentation
du fichier sans changer les résultats.

Sorties de données : `../sillage-data/Resources/explorer.sqlite3` (ignoré par les règles
existantes `resources/*.sqlite3`), source et copies documentaires sous
`.cache/explorer/` (déjà ignoré). Aucun dataset ne doit être ajouté à Git.
Les petits fichiers `explorer-manifest.json`, `explorer-provenance.json` et
`explorer-report.json` sont destinés au suivi de version. Le bundle copie
`explorer.sqlite3` à côté de `lexicon.sqlite3`, ainsi que les trois notices JSON.
La préparation n’est jamais exécutée au lancement de l’application.

Construction complète vérifiée le 23 octobre 2026 : **980 987 904 octets**
(935,54 Mio), SHA-256
`e4495e4a0f25243e0337f69450f6f6bc8262e5a8eb124c15684e7eb6bc76fe4e`.
L’index contient 2 112 393 notices, 2 112 002 documents de définitions FTS,
142 694 lignes Lexique, 125 653 graphies Lexique distinctes, 46 211 lemmes
normalisés et 71 252 transcriptions phonémiques distinctes. Les 153 951 notices
qui correspondent à une graphie/catégorie Lexique constituent la couverture
effective des filtres combinant les deux sources : les fréquences et syllabes
ne couvrent donc pas les 2,1 millions de notices du Wiktionnaire.

Couverture Wiktionnaire : 461 255 notices avec étymologie, 309 292 avec citation
référencée, 52 219 avec registre reconnu, 240 785 avec domaine source, et
293 421 présentant au moins une mention de date parmi les 60 premières preuves
examinées. Ces derniers nombres décrivent la source et les bornes d’extraction,
pas des premières attestations ni une chronologie éditorialement vérifiée.
Les détails et étiquettes comptées sont dans `resources/explorer-report.json`.

## Critères effectifs

Toutes les conditions sont combinées avec **ET** sur une même notice
Wiktionnaire. Une liste de valeurs d’un critère utilise **OU**. Les critères
Lexique doivent être satisfaits par **une même ligne** de même graphie
normalisée et catégorie ; on ne mélange pas les fréquences de deux lignes pour
faire satisfaire deux bornes. Cela reste une correspondance orthographique et
grammaticale entre sources, pas une désambiguïsation des sens homographes.
Les étiquettes de registre et domaine sont celles d’au moins un sens de la
notice ; deux critères ne garantissent pas qu’ils portent sur le même sens.

Capacités distinctes, sans compter les bornes minimale et maximale comme deux
fonctions ni les alias de paramètres :

1. Mot exact.
2. Préfixe.
3. Sous-chaîne littérale.
4. Suffixe littéral.
5. Motif entier `*` / `?` ; crochets littéraux, pas de regex utilisateur.
6. Anagramme complète, lettres seules et multiplicité conservée.
7. Anagramme avec un ou deux jokers `?` représentant chacun a…z.
8. Rime calculée depuis les transcriptions sources (dernière voyelle prononcée
   et consonnes suivantes ; pas d’analyse métrique).
9. Termes de définition indexés FTS5 : tous les tokens littéraux doivent figurer
   dans l’ensemble des définitions d’une notice ; pas de radical, de synonymie,
   de lemmatisation ou d’opérateurs FTS interprétés.
10. Homophones : transcription `phon` Lexique identique ; graphie normalisée
    recherchée exclue. Ce codage est phonémique et n’est pas une conversion
    orthographe → sons créée par Sillage.
11. Recherche d’une transcription phonémique Lexique entière, sensible à la
    casse (`S`, `E`, `@`, etc.) ; ce n’est pas de l’API.
12. Flexions d’un lemme déclaré par Lexique, lemme exact après normalisation.
13. Proximité orthographique dans le vocabulaire publié **Lexique** : distance
    de Levenshtein bornée 0…2, sans transposition, accents neutralisés.
14. Inclusion et exclusion d’une catégorie grammaticale déclarée.
15. Intervalle de longueur en lettres après normalisation (ligatures `œ` → `oe`,
    `æ` → `ae` ; espaces, tirets et apostrophes non comptés).
16. Intervalle de syllabes, valeur publiée Lexique (pas un estimateur graphique).
17. Registre déclaré : familier, argot, littéraire, vieilli, etc. L’absence de
    registre n’est jamais interprétée comme « neutre ».
18. Domaine `topics` déclaré par la source ; clé brute normalisée, par exemple
    `computing`, `botany` ou `nautical` ; aucune traduction supposée.
19. Genre déclaré (`m`, `f`, `n`).
20. Nombre grammatical déclaré (`s`, `p`).
21. Intervalle de fréquence livres, occurrences par million.
22. Intervalle de fréquence sous-titres, occurrences par million, indépendant.
23. Lettres obligatoires, multiplicité respectée (`ee` impose deux e).
24. Lettres exclues, sans signification particulière de leur répétition.
25. Sous-chaîne exclue, littérale et normalisée.
26. Exclusion des notices déclarées comme formes fléchies dans le Wiktionnaire.
    Ce filtre ne certifie pas une analyse morphologique exhaustive.
27. Présence/absence d’espaces ou de ponctuation dans la vedette : `multiword`
    est vrai dès qu’un caractère n’est pas une lettre, y compris tiret/apostrophe.
28. Présence/absence d’un texte étymologique dans la notice.
29. Présence/absence d’au moins un exemple ayant une référence source réelle.
30. Sensibilité aux accents dans les modes orthographiques exact/préfixe/
    contient/suffixe/motif, en NFC et sans distinction de casse.

Comme dans `search`, les modes anagramme et rime excluent la graphie normalisée
recherchée. Le mode à jokers accepte aussi une chaîne faite uniquement d’un ou
deux `?`, avec les mêmes bornes de résultats et de temps.

L’index supplémentaire porte sur les **vedettes de notices**. Il ne duplique
pas toutes les graphies présentes uniquement dans les tableaux de conjugaison.
Les huit modes du `search` historique conservent leur couverture d’alias.

## Contrat Python et JSONL intégré

Les deux méthodes publiques sont raccordées à `server.py` dans
`apps/macos/Sources/SillageCore/EngineClient.swift`. Types publics dans
`apps/macos/Sources/SillageCore/AdvancedLexicon.swift` :

```swift
public func exploreSearch(query: String, mode: String = "prefix",
                          filters: ExplorerFilters = .init(), limit: Int = 60)
    async throws -> ExplorerSearchResult {
    try await request("explore_search", params: ExploreSearchParameters(
        query: query, mode: mode, filters: filters, limit: limit))
}

public func lexicalProfile(word: String, entryID: String? = nil, limit: Int = 40)
    async throws -> LexicalProfile {
    try await request("lexical_profile", params: LexicalProfileParameters(
        word: word, entryID: entryID, limit: limit))
}
```

Une instance `LexicalExplorer(lexicon)` par serveur, après la création de
`Lexicon`, puis `explorer.close()` avant `lexicon.close()`. Aucune reconstruction
automatique. Fonctions publiques :

```python
from sillage.lexical_explorer import LexicalExplorer, explore_search, lexical_profile
explorer = LexicalExplorer(lexicon)
explore_search(explorer, query="", mode="prefix", filters=None, limit=60)
lexical_profile(explorer, word="sillage", entry_id=None, limit=40)
# Paramètre JSON entryID -> argument Python entry_id.
```

`explore_search` reçoit `{query:String="",mode:String="prefix",filters:Object={},limit:Int=60}`.
Modes exacts : `all`, `exact`, `prefix`, `contains`, `suffix`, `pattern`,
`anagram`, `anagram_wildcard`, `rhyme`, `definitions`, `homophones`, `phonetic`,
`lemma`, `nearby`. `all` exige un critère ; une requête vide avec filtres passe
en mode `all`. `maxDistance` vaut 1 par défaut en `nearby`.
`maxDistance` exige ce mode et un mot non vide ; une option d’accent seule
ne constitue pas un critère de parcours.

Filtres optionnels (les champs absents ou null sont ignorés) :

- `[String]` : `partsOfSpeech`, `excludePartsOfSpeech` (codes Wiktextract `noun`,
  `name`, `verb`, `adj`, `adv`, `pron`, `prep`, `conj`…), `registers` (étiquettes
  françaises), `domains` (clés sources), `genders`, `numbers`.
- `Int` : `minLength`, `maxLength`, `minSyllables`, `maxSyllables`, `maxDistance`.
- `Double` : `minBooksFrequency`, `maxBooksFrequency`,
  `minSubtitlesFrequency`, `maxSubtitlesFrequency`.
- `String` : `requiredLetters`, `excludedLetters`, `excludeContains`,
  `definition` (filtre FTS combinable avec un autre mode), `lemma`.
- `Bool` : `headwordsOnly`, `multiword`, `exactAccents`, `hasEtymology`,
  `hasCitation`. Faux signifie absence seulement pour les trois critères
  `multiword`, `hasEtymology`, `hasCitation` ; `headwordsOnly:false` et
  `exactAccents:false` conservent le comportement par défaut.

Résultat `ExplorerSearchResult` :
`{words:[String],source:String,license:String,scope:String,message:String?,available:Bool,truncated:Bool,totalEntries:Int}`.
`totalEntries` est la taille du corpus indexé, pas un nombre de réponses.
`truncated` indique qu’un résultat supplémentaire a effectivement été trouvé.
Une limite 0 renvoie une liste vide. Tri déterministe par graphie normalisée,
puis graphie d’origine ; aucun classement de pertinence supposé.

`lexical_profile` reçoit `{word:String,entryID:String?,limit:Int=40}`.
Résultat `LexicalProfile` :
`{word,selectedEntryID:String?,choices:[LexicalProfileChoice],history:[LexicalHistoryEvidence],meanings:[LexicalProfileMeaning],frequencies:[LexicalCorpusFrequency],source,license,scope,message:String?}`.

- `LexicalProfileChoice` : `{entryID,word,partOfSpeech}`. Sans `entryID`, une
  seule notice peut être sélectionnée automatiquement ; en présence de
  plusieurs notices, histoire et sens restent vides, et le message demande
  une sélection. Les fréquences orthographiques restent séparées.
- `LexicalHistoryEvidence` : `{kind:"etymology"|"citation",text,reference,sourceURL,originalURL:String?,dates:[LexicalDateMention],senseIndex:Int?}`.
  Références et textes sources conservés. Les liens mènent à l’article
  Wiktionnaire transmettant la preuve, pas nécessairement à l’œuvre numérisée.
  `originalURL` conserve un lien HTTP(S) explicitement fourni par la référence,
  lorsqu’il existe ; aucun lien n’est déduit du titre ou du nom d’auteur.
- `LexicalDateMention` : `{label,startYear:Int?,endYear:Int?,precision:"yearMention"|"centuryMention",uncertain:Bool,role:"citationReference"|"etymologyContext"}`.
  Toute date a `uncertain:true` : la relation à la première utilisation du mot
  n’a pas été établie. Les années sont cherchées dans les références de
  citations, pas dans leur texte. Des années multiples (œuvre, traduction,
  réédition) restent plusieurs mentions ; aucun intervalle continu n’est
  inventé. Les numéros de page précédés de `page`, `p.`, etc. sont exclus.
  Les siècles sont les bornes conventionnelles : XIIe = 1101…1200.
  Les mentions explicites avant notre ère conservent leur libellé avec bornes
  numériques nulles ; elles ne sont pas converties accidentellement en dates
  de notre ère. L’extracteur repère les années 1000…2029 et les siècles I…XXI ;
  les autres indications restent dans le texte original sans date structurée.
- `LexicalProfileMeaning` : `{senseIndex:Int,definitions:[String],registers:[String],labels:[String]}`.
  Indices zéro d’origine ; registres et autres étiquettes ne sont pas datés
  artificiellement. Un contexte étymologique daté reste distinct des
  registres actuels de la notice.
- `LexicalCorpusFrequency` : `{word,lemma,partOfSpeech,gender:String?,number:String?,phonetic,syllables:Int?,booksPerMillion:Double?,subtitlesPerMillion:Double?,lemmaBooksPerMillion:Double?,lemmaSubtitlesPerMillion:Double?,sourceURL,license,scope}`.
  Chaque ligne Lexique reste séparée, y compris des lignes de même graphie.
  Avec une notice sélectionnée, graphie NFC exacte sans casse et catégorie
  sont exigées. Les fréquences de forme et de lemme sont **les valeurs
  publiées**, jamais recalculées, additionnées, ou réparties entre sens.
  Zéro publié est 0 ; absent est null/liste vide. Aucune courbe historique.

La résolution du mot d’un profil reprend uniquement les liens de flexion
déclarés du lexique (au plus 64 notices, 8 lemmes), afin qu’un `entryID` de
lemme obtenu par `lookup` d’une flexion reste valide. Elle ne rapproche aucun
homographe par ressemblance graphique ni famille supposée. Le changement de
sélection invalide immédiatement le profil dans le contrôleur Swift local.

## Bornes et états d’indisponibilité

Recherche : 128 caractères Unicode valides, au plus 12 termes FTS, 16 valeurs
par liste, 200 résultats ; proximité : mot de 2 à 32 caractères, distance 0…2.
Longueurs/syllabes 0…128 ; fréquences 0…1 000 000, finies. Les paramètres
inconnus, booléens à la place de nombres, intervalles inversés et surrogate
isolés sont rejetés. Le serveur peut convertir ces `ValueError` en
`INVALID_PARAMS`, selon son contrat existant.

Chaque requête de recherche ou de fréquence est limitée à 2 secondes et
12 millions d’instructions SQLite, vérifiées toutes les 1 000 instructions.
Les filtres sont appliqués avant `LIMIT`, sans échantillon de candidats
silencieusement tronqué. Une interruption renvoie une erreur explicite,
**aucun résultat partiel**. Les opérateurs FTS sont neutralisés, tous les
paramètres SQL sont liés et aucun regex utilisateur n’est exécuté.

Les profils lisent au plus 64 payloads originaux, chacun borné à 4 Mio
décompressés. Au plus 60 preuves et 60 sens, 12 dates par preuve ; textes
étymologiques 12 000 caractères, citations/références 4 000, définitions
4 000 par sens (16 par sens). La recherche FTS indexe au plus 65 536 caractères
de définitions par notice, avec troncatures comptées dans le rapport.

Index absent, version différente, base incomplète, empreinte Wiktionnaire
différente ou schéma illisible : recherche `available:false` et message
explicite ; histoire directe conservée et fréquences absentes. L’empreinte
inclut provenance, compte d’entrées et taille du SQLite source. La vérification
de préparation contrôle en plus le SHA-256 du SQLite publié et du manifeste.

## Validation

Les tests exécutent de vraies requêtes contre de petits index construits par
le même outil : Unicode décomposé/ligatures, filtres combinés, FTS et phonèmes,
homographes, dates incertaines, unités/absence/zéro, paramètres hostiles,
interruption sans résultats partiels, lecture seule, empreinte périmée et
préservation atomique. Un test conditionnel exerce le corpus officiel préparé
quand il est installé. Le rapport de construction donne les comptages et la
couverture exacts de cette version.

Sous Linux, les modèles Foundation peuvent être compilés et décodés. L’analyse
syntaxique des vues avec une cible macOS ne constitue ni une vérification de
types SwiftUI/AppKit ni un essai de l’interface sur Mac.
