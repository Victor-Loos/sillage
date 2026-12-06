# Intégration dictionnaires et guides

Périmètre de l’agent dictionnaires : `engine/sillage/lexicon.py`,
`engine/sillage/guides.py`, `resources/`, `tools/prepare-lexicon.py`,
`engine/tests/test_lexicon.py`, `engine/tests/test_guides.py` et ce document.
Le script `tools/benchmark-lexicon.py` mesure les latences sur le corpus installé.
Ne pas modifier les fichiers serveur, moteur ou Swift pour intégrer ce module.

## API à raccorder dans server.py

```python
from sillage.lexicon import Lexicon
from sillage.guides import guides

lexicon = Lexicon(data_dir)  # chemin du --data-dir, par défaut resources/
# op lookup:    lexicon.lookup(params.get("word", ""))
# op search:    lexicon.search(params.get("query", ""),
#                            mode=params.get("mode", "prefix"),
#                            limit=params.get("limit", 30))
# op guides:    guides(params.get("query"))
# op status:    resultat["lexicon"] = lexicon.status()
# op conjugate: utiliser analysis.conjugate ; si indisponible,
#               lexicon.conjugate(params.get("verb", ""))
# à l'arrêt:    lexicon.close()
```

Les méthodes renvoient directement les objets `result` du contrat, sans enveloppe
`id`/`result`. Une requête invalide lève `ValueError`, à traduire en erreur de
protocole. L’absence de base produit des listes vides, un total nul et un état
explicite. Aucune connexion réseau à l’exécution. Un objet est utilisé sur un seul
thread ; ouvrir un objet par thread si le serveur devient concurrent.

Le module fournit également `lookup(word, data_dir=None)`,
`search(query, limit=30, mode="prefix", data_dir=None)`, `status(data_dir=None)` et
`conjugate(verb, data_dir=None)` pour l’intégration fonctionnelle.

Les statistiques et la provenance détaillées sont accessibles par
`lexicon.metadata()`. `totalEntries` est le nombre d’entrées grammaticales du
corpus entier, jamais le nombre de résultats filtrés.

## Construire et reproduire le corpus

La base réellement produite est `../sillage-data/Resources/lexicon.sqlite3`. L’archive brute
complète est conservée localement dans
`../sillage-data/Resources/lexicon-source/frwiktionary-2026-10-01.jsonl.gz`. Le verrou
`resources/lexicon-source.json` enregistre SHA-256, taille, dates du dump et de
l’extraction, URL et révisions de Wiktextract. Le rapport généré
`resources/lexicon-report.json` contient les comptes exacts, la couverture par
champ et l’empreinte de la base.

```sh
python3 tools/prepare-lexicon.py --download
# Reconstruction depuis la même archive locale, sans réseau :
python3 tools/prepare-lexicon.py
# Autre emplacement de sortie :
python3 tools/prepare-lexicon.py --output /chemin/donnees/lexicon.sqlite3
```

Prérequis : Python 3.10 ou supérieur, bibliothèque standard avec SQLite, FTS5 et
tokenizer `trigram`. Aucun paquet pip, Node ou extracteur Wiktextract n’est requis
pour importer cette archive déjà extraite. Le tokenizer est testé avant l’import.
L’archive est de 736 596 809 octets ; prévoir plusieurs Go supplémentaires pour
la base, ses index et les tris temporaires. La taille finale mesurée figure dans
le rapport. SQLite limite le cache de construction à 64 Mio et utilise le disque
pour les tris ; le lecteur décompresse une ligne JSON à la fois.

Le téléchargement et la construction écrivent dans des fichiers temporaires,
puis publient par remplacement atomique. Une erreur d’empreinte, de JSON ou une
absence d’entrées françaises conserve la base publiée précédente. Les imports
concurrents ont des fichiers temporaires distincts ; il reste préférable de n’en
exécuter qu’un. Ne pas distribuer un fichier `.building-*` : seuls le nom final et
le rapport `complete: true` indiquent une construction terminée. La base ouverte
dans un processus existant doit être fermée puis rouverte après une mise à jour.

L’URL Kaikki est **mutable**. `--download` n’écrase pas une archive locale existante
et vérifie toujours l’empreinte épinglée lors d’un nouvel import de l’archive par
défaut. Si Kaikki remplace son fichier, un nouveau téléchargement pourra être
refusé : utiliser l’archive conservée ici pour reproduire cette version. Pour une
mise à jour volontaire, acquérir une nouvelle archive et ses métadonnées,
conserver son empreinte et utiliser un nouveau verrou, sans renommer silencieusement
la version actuelle. Les octets d’une base peuvent varier entre versions de
SQLite/zlib ; le test de reproductibilité vérifie deux imports identiques dans le
même environnement.

L’importeur accepte aussi `--input fichier.jsonl`, `.jsonl.gz` ou `.jsonl.bz2`,
`--sha256 EMPREINTE`, `--source-lock verrou.json` et `--url URL`. Une entrée
personnalisée n’hérite pas silencieusement du hash de production ; fournir son
empreinte explicitement. Le format attendu est celui de **frwiktionary brut**,
avec `lang_code: "fr"` et des définitions françaises. Un fichier anglais dont les
entrées françaises auraient des définitions anglaises n’est pas une source
compatible sur le plan éditorial : le filtre de langue ne détecte pas la langue
des définitions. Le verrou livré désigne expressément l’édition française.

## Source retenue et informations conservées

Le corpus choisi est l’extraction brute du Wiktionnaire francophone par
[Kaikki / Wiktextract](https://kaikki.org/frwiktionary/rawdata.html), dump du
1er octobre 2026, extraction annoncée du 20 octobre. Seuls les enregistrements de
langue française sont importés ; ancien français et autres langues ne sont pas
fusionnés avec le français contemporain. Les noms propres, termes rares,
locutions, variantes et formes conjuguées présents dans la source sont conservés.
Une « entrée » du rapport correspond à une notice source (mot, catégorie
grammaticale, étymologie éventuelle), pas nécessairement à un lemme distinct.
Le grand nombre de formes verbales explique une partie importante du volume.

Cette source fournit simultanément définitions françaises, exemples référencés,
étymologies, relations lexicales, formes et IPA dans un format importable sans
outillage lourd. La [documentation de Remède](https://github.com/camarm-dev/remede/blob/main/PARSING.md) décrit aussi un assemblage de
services tiers pour certains champs ; cette distribution privilégie une seule
provenance explicite, sans recopier ces services ni mélanger leurs conditions de
réutilisation. Aucun corpus de démonstration n’est activé comme remplacement.

Chaque notice JSON française est conservée intégralement, compressée avec zlib,
dans `entries.payload`. Cela préserve notamment les sens, labels, traductions,
références, informations de prononciation et métadonnées que le protocole Swift
ne sait pas toutes représenter. La projection `LexicalEntry` :

- fournit les définitions et leurs labels d’usage disponibles ;
- conserve le texte et la référence des exemples ;
- réunit les synonymes et antonymes de la notice et de ses sens ;
- conserve les formes et leurs tags source ;
- donne les IPA disponibles, l’étymologie, le genre et la catégorie grammaticale ;
- rassemble dans `related` les dérivés et relations d’hyperonymie, d’hyponymie,
  de méronymie et d’holonymie disponibles ; le type exact reste dans le JSON brut ;
- expose attribution, URL de l’article d’origine et licence sur chaque entrée.

Les champs absents restent vides ou nuls. Aucun synonyme, antonyme, exemple,
lemme, IPA ou paradigme n’est inventé pour améliorer artificiellement la couverture.
Les relations ne sont pas transférées automatiquement d’un homonyme à un autre.
La liste aplatie du protocole perd l’association précise entre un synonyme et son
sens ; cette association reste consultable dans la notice brute.

## Recherche locale et formes

La normalisation utilise Unicode NFKD, `casefold`, suppression des diacritiques,
expansion de `œ`/`æ`, harmonisation des apostrophes et tirets, et espaces réduites.
Elle sert aux index uniquement : les graphies et textes affichés sont conservés.
Cette recherche rapproche volontairement certains mots distincts par leurs
accents ; l’orthographe exacte reste prioritaire dans `lookup`.

- `prefix` : intervalle sur un index B-tree couvrant `(normal, word)`, y compris
  pour une seule lettre ;
- `contains` : FTS5 trigram pour trois caractères et plus, index FTS compact de
  unigrammes/bigrammes pour un ou deux caractères ; vérification littérale
  supplémentaire, sans syntaxe SQL/FTS interprétée depuis la saisie ;
- `anagram` : signature triée des lettres normalisées, multiplicité conservée,
  espaces et ponctuation ignorées, requête elle-même exclue ;
- `exact` : graphie complète normalisée ; `suffix` : finale littérale ;
- `pattern` : graphie entière avec `*` et `?`, sans autre syntaxe ;
- `anagram_wildcard` : au plus deux `?`, substituant des lettres latines dans
  l’index des signatures. Pas de recherche de sous-anagrammes ;
- `rhyme` : égalité sur la dernière voyelle prononcée et la suite consonantique,
  à partir des IPA et rimes de la source. Les voyelles nasales et les qualités
  vocaliques restent distinctes. Le schwa final est ignoré s’il suit une autre
  voyelle. Aucun suffixe orthographique n’est présenté comme une rime phonétique.

Les rimes sont des correspondances de finale phonétique, proches de la rime
pauvre : ce n’est ni une analyse de vers, ni un classement pauvre/suffisante/riche.
Les variantes régionales peuvent multiplier les correspondances ; les notations
IPA alternatives ambiguës sont ignorées. Sans IPA ni rime source, le résultat
est vide. Une graphie inconnue ne déclenche pas de prononciation synthétisée.

Les mots et locutions de la source, les formes déclarées et les conjugaisons
avec pronom sont recherchables. L’import indexe aussi les formes débarrassées de
leur sujet (`nous lisons` → `lisons`). `lookup` retourne d’abord les notices de la
graphie demandée, puis les lemmes liés par les formes déclarées ou les liens
explicites `form_of`/`alt_of`. Il conserve les homonymes et n’applique pas de
lemmatisation heuristique en cas d’absence de lien. `conjugate` est un repli
fondé uniquement sur les formes attestées ; préférer le conjugueur Grammalecte
du moteur lorsqu’il est disponible. Ce repli exige un infinitif et refuse les
graphies sans accents qui correspondent à plusieurs verbes distincts ; il ne
fusionne pas les paradigmes des lemmes possibles d’une forme fléchie.

La limite de recherche est de 30 par défaut, plafonnée à 200 ; zéro renvoie une
liste vide. Les requêtes lexicales dépassant 256 caractères sont refusées. Les
recherches très communes sont repérées par une sonde bornée dans l’index FTS ou
l’index de rimes. Au-delà de 8 192 correspondances, le parcours utilise l’index
alphabétique couvrant et s’arrête à la limite demandée, avec contrôle littéral ou
phonétique. Cela évite de charger et trier des millions de graphies. Les réponses
larges sont alors alphabétiques ; les réponses sélectives privilégient les notices
non fléchies avant les formes. L’ordre ne constitue pas un score de fréquence ou
de qualité littéraire. Il n’y a pas de réseau, de télémétrie, de correction floue
ni de téléchargement implicite lors d’une recherche.

Les nouveaux modes partagent une limite de deux secondes d’exécution SQL par
recherche, avec erreur explicite si un motif est trop large. Voir [SEARCH.md](SEARCH.md).
Les citations référencées, dérivés/apparentés et concordances disposent de
rubriques dédiées et d’un index d’exemples complémentaire : [USAGES.md](USAGES.md).

## Guides et identifiants moteur

`resources/guides-fr.json` contient 78 articles originaux et leurs exemples,
répartis entre grammaire, orthographe, ponctuation, typographie, vocabulaire,
style et rédaction, avec 234 exemples originaux. Les 16 premiers ajouts portent notamment
sur le passif, les négations combinées, les constructions nominales, la portée
des restrictions et la progression de l’information. Les 20 suivants développent
la syntaxe, les corpus, l’histoire, la fréquence et la relecture du sens.
Voir [REVISION.md](REVISION.md) et [DEEP-ANALYSIS.md](DEEP-ANALYSIS.md).
Les règles conditionnelles et les variantes admises sont
explicitées, notamment `laissé + infinitif`, les rectifications de 1990 et les
différences typographiques France/Québec. Les références documentaires sont
indiquées dans le fichier source ; elles ne sont pas copiées dans les articles.

La fonction `guides(query=None)` cherche tous les termes, sans distinction
d’accents ou de casse, dans titres, résumés, corps, exemples et mots-clés ; les
titres sont favorisés. Un identifiant exact renvoie un seul article. Les
identifiants émis actuellement par le moteur sont présents **comme IDs**, et pas
seulement comme mots-clés : `accords`, `conjugaison`, `espaces-insecables`,
`concision`, `phrases-longues`, `repetitions`. Les autres identifiants sont eux
aussi stables. La recherche de guides est limitée à 512 caractères. Le fichier
doit être inclus parmi les ressources de l’application, y compris si la grosse
base est installée ailleurs.

## Vérifications

```sh
PYTHONPATH=engine python3 -m unittest discover -s engine/tests -p 'test_lexicon.py' -v
PYTHONPATH=engine python3 -m unittest discover -s engine/tests -p 'test_guides.py' -v
python3 tools/benchmark-lexicon.py --output resources/lexicon-benchmark.json
python3 engine/sillage/server.py --data-dir ../sillage-data/Resources --request \
  '{"id":"lex-1","op":"lookup","params":{"word":"chevaux"}}'
```

Les tests couvrent import réel de fixtures gzip, sélection de la langue,
reproductibilité, contrôle d’empreinte, conservation de la base après échec,
lecture strictement itérative, provenance, droits de lecture, accents et ligatures,
liens morphologiques, syntaxe littérale, recherches courtes, rimes nasales,
anagrammes avec multiplicité, conjugaison attestée, guides et IDs moteur. Quatre
tests supplémentaires, dont un test JSONL bout en bout, vérifient automatiquement
le corpus complet lorsqu’il est installé. Les 27 tests lexicaux et de guides
passent avec cette version du corpus. Les timings du benchmark portent sur cette machine et indiquent leur
état de cache ; ils ne constituent pas une promesse de latence sur tous les Mac.

L’import contrôle les index FTS et l’intégrité SQLite avant publication. Les
données communautaires et leur extraction peuvent contenir des erreurs ou des
omissions ; les exemples ne sont pas tous contemporains et la couverture des
antonymes n’est pas exhaustive. Les compteurs par champ mesurent la présence
d’information, pas sa validation linguistique manuelle.

## Couverture de la version épinglée

Mesures calculées sur l’intégralité de l’archive acquise le 22 octobre 2026 :

- 7 497 189 notices source parcourues ; 5 384 796 notices d’autres langues écartées ;
- 2 112 393 notices françaises, dont 1 549 949 notices de formes fléchies ;
- 2 035 520 graphies d’entrée distinctes ; 6 855 759 mots ou locutions
  recherchables après indexation des formes et des conjugaisons ;
- 2 657 553 sens source ; 2 658 914 textes de définition après projection,
  répartis dans 2 112 002 notices ;
- 721 248 exemples avec leurs références disponibles, dans 333 356 notices ;
- 154 391 synonymes rattachés à des notices, dans 73 212 notices ;
- 21 791 antonymes rattachés à des notices, dans 15 633 notices ;
- étymologie dans 461 255 notices ; IPA dans 1 798 194 notices ;
- 5 763 151 formes déclarées, présentes dans 1 693 167 notices ;
- relations apparentées dans 135 394 notices ;
- 9 198 388 liens d’alias forme → notice et 1 561 477 liens forme → lemme ;
- 3 766 302 paires de rime, couvrant 3 737 717 graphies recherchables.

Les compteurs de synonymes et d’antonymes additionnent les valeurs distinctes par
notice ; un même mot peut figurer dans plusieurs notices. Ils ne représentent pas
autant de mots uniques. Les définitions sont des textes projetés et dédupliqués
dans chaque notice : plusieurs glosses peuvent appartenir au même sens source.
Les 562 444 notices non marquées comme formes ne sont pas toutes des lemmes
usuels : elles comprennent aussi noms propres, locutions, variantes et affixes.
La présence de formes déclarées ne garantit pas un paradigme complet.

Le rapport `resources/lexicon-report.json` est produit après les contrôles FTS et
SQLite et donne aussi les tailles exactes et les empreintes. La base produite ici
pèse **3 704 569 856 octets**, soit 3 532,95 Mio ou environ 3,45 Gio. Sa construction
a pris 2 317 secondes sur cette machine. L’archive de 736 596 809 octets reste
conservée localement. Le rapport constitue le relevé de référence pour toute
reconstruction de cette archive.

Le benchmark réel enregistré dans `resources/lexicon-benchmark.json` mesure 12
requêtes avec trois répétitions, Python 3.12.3 / SQLite 3.45.1 sous Linux WSL2,
cache système non vidé. Les médianes observées vont de 0,056 à 24,078 ms : préfixe
`ecol` 0,108 ms, contient `e` 0,508 ms, contient `constitution` 24,078 ms, rime
`pont` 3,344 ms et anagramme `niche` 0,056 ms. Ces valeurs ne mesurent pas un
démarrage à cache disque froid et ne préjugent pas des performances macOS.

## Attribution et distribution

Conserver `resources/LEXICON-NOTICE.txt`, `resources/CC-BY-SA-4.0.txt`, le verrou et
le rapport avec la base distribuée. Le texte lexical est distribué sous
[CC BY-SA 4.0 selon la déclaration du Wiktionnaire](https://fr.wiktionary.org/wiki/Wiktionnaire:Licence),
avec attribution aux contributeurs et liens vers les articles et leurs historiques.
Les guides originaux sont aussi sous CC BY-SA 4.0, attribution « Sillage, 2026 ».
Le code conserve la licence du dépôt. Les citations d’œuvres et médias pointés
dans les notices ont leur statut propre ; aucun média n’est inclus et aucune
licence globale sur les œuvres citées n’est revendiquée. Les liens de provenance
sont conservés mais l’archive Kaikki n’indique pas un numéro de révision Wikimedia
pour chaque notice : la reconstruction exacte repose sur l’archive épinglée.
