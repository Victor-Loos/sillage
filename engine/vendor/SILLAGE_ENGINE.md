# Moteur embarqué Sillage

Cette arborescence contient l’archive officielle **Grammalecte 2.3.0** et ses
48 fichiers d’origine, sans modification. L’application ne télécharge rien à
l’exécution. Les fichiers `.py` sont les sources Python distribuées en amont.

- Source : https://www.grammalecte.net/zip/Grammalecte-fr-v2.3.0.zip
- Version annoncée : https://www.grammalecte.net/
- SHA-256 de l’archive : `aaa4219704857778038ecc1db18f6a907994c0125b8e762dcecc69130280684f`
- Licence : GPL 3, textes originaux `LICENSE.txt` et `LICENSE.fr.txt`.
- Copyright et notices conservés dans les sources et `grammalecte/README.txt`.

`python3 tools/prepare-engine.py` télécharge cette version exacte, vérifie son
empreinte, extrait les fichiers après contrôle des chemins, puis écrit
`grammalecte-manifest.json` avec l’empreinte de chaque fichier. `--archive PATH`
permet une préparation hors ligne. `--verify` vérifie l’installation sans réseau.
Une empreinte épinglée garantit la reproductibilité ; elle ne constitue pas une
signature indépendante de l’éditeur. Les fichiers sous `grammalecte/` doivent
être embarqués avec les licences et le manifeste.

Le moteur vérifie les fichiers avant import, contrôle la version et exécute un
contrôle grammatical réel au démarrage. En cas d’absence, de fichier altéré ou
d’échec, `engine.available` vaut `false` et explique la cause. Les statistiques,
répétitions, conseils de style Sillage et quelques règles de typographie restent
utilisables ; aucune faute grammaticale ou orthographique n’est simulée.

## Intégration Python / application

Python **3.10+**, bibliothèque standard uniquement pour le code Sillage. Testé
ici sous Python 3.12 / Linux. Aucun exécutable macOS ni Python macOS n’est produit
par l’agent moteur.

```
python3 engine/sillage/server.py --stdio --data-dir /chemin/Resources
python3 engine/sillage/server.py --request '{"id":"test","op":"status","params":{}}'
python3 -m unittest discover -s engine/tests -v
```

Les sept opérations du contrat sont implémentées : `analyze`, `lookup`, `search`,
`conjugate`, `guides`, `status`, `rewrite`. `analysis.py`
expose `analyze(text, options=None)`, `conjugate(verb)`, `engine_status()` et
`get_engine()`. `server.py` expose `EngineServer(data_dir)`, `handle(request)`,
`process_line(server, line)` et `serve(server, input_stream, output_stream)`.
Les modules `sillage.lexicon.Lexicon` et `sillage.guides.guides` sont chargés
avec un fallback explicite si l’import échoue. Le conjugueur lexical est utilisé
si Grammalecte est absent ou ne connaît pas le verbe, seulement s’il possède des
formes attestées. Les `guideID` émis désignent des articles du corpus original.

Toutes les plages des observations et répétitions sont en unités UTF-16.
Les accents décomposés sont normalisés pour l’analyse puis les plages sont
reconverties vers le texte original, sans laisser de diacritique isolé.
Les statistiques `characters` comptent les points de code Unicode, et non les
grappes visuelles ; `paragraphs` compte les lignes non vides. Les unités lexicales
incluent les mots apostrophés et composés. Le temps de lecture est estimé à
200 mots/minute. `readability` est une estimation Kandel–Moles bornée de 0 à 100
avec comptage approximatif des syllabes ; `lexicalDiversity` est entre 0 et 1.
Les répétitions recensent les mots de contenu apparaissant au moins trois fois ;
une observation est émise quand deux occurrences sont séparées de 50 mots au
maximum. Les phrases de plus de 35 mots donnent un conseil sans remplacement.
Les règles de style ne prétendent pas analyser la sémantique.

`ignoredWords` ignore l’orthographe et les répétitions des mots concernés
(casse et apostrophes normalisées) ; il ne supprime pas un accord grammatical
portant sur plusieurs mots. `ignoredRules` utilise les `ruleID` renvoyés, ou
`source:ruleID`. Les réglages ne se propagent pas aux requêtes suivantes.
`reform1990=false` sélectionne réellement `fr-classic.json` ; `true` sélectionne
`fr-reform.json`, ce qui peut signaler une graphie traditionnelle. Grammalecte
conserve certaines variantes modernes dans son dictionnaire classique.

La conjugaison renvoie tous les temps simples et composés du paradigme
Grammalecte (22 tableaux pour un verbe complet), les deux formes du conditionnel
passé, infinitifs, participes et impératifs. Les tableaux et formes inexistants
des verbes défectifs sont omis. Les participes identiques non répertoriés en
double par Grammalecte ne sont pas inventés. Les pronoms sont séparés des formes,
avec `j’` pour une élision. Les formes pronominales sont acceptées, y compris
`s’en aller` et les verbes essentiellement pronominaux. L’usage impersonnel
`s’agir` est restreint à la troisième personne du singulier. Les accords de
composés suivent le masculin par défaut du conjugueur ; les options de féminin,
de négation ou d’interrogation ne figurent pas dans le contrat.

## Reformulation llama.cpp locale

Le runtime n’est pas inclus dans la distribution Python. Installer un
**llama-server** récent prenant en charge `--offline`, `--no-webui` et
`/v1/chat/completions`, puis choisir un modèle GGUF de dialogue compatible.
Référence runtime : https://github.com/ggml-org/llama.cpp/tree/master/tools/server

- `SILLAGE_LLAMA_SERVER` : chemin de l’exécutable (ou `llama-server` dans PATH).
- Chemins embarqués recherchés : `DATA_DIR/bin/llama-server`,
  `backend/vendor/bin/llama-server`, `backend/vendor/llama.cpp/bin/llama-server`.
- `SILLAGE_MODEL_PATH` : modèle par défaut ; `params.modelPath` le remplace.
- `SILLAGE_REWRITE_TIMEOUT` : délai total chargement et génération, 120 s par
  défaut, maximum 600 s.

Le statut signale séparément runtime et modèle absents. `available=true`
signifie que l’exécutable et l’en-tête GGUF sont présents ; le chargement vérifie
la compatibilité réelle. Un choix de modèle réussi reste sélectionné pour le
processus serveur courant. Aucun téléchargement de modèle n’est automatique.

Une requête lance un processus privé lié à `127.0.0.1` sur un port libre, avec
`--offline` et l’interface web désactivée. Les variables `LLAMA_ARG_*` héritées
sont retirées et le client HTTP ignore les proxies. Aucun service distant ni
clé API n’est utilisé. Le processus est arrêté et attendu dans tous les cas,
avec arrêt forcé à l’expiration du délai. Le modèle est rechargé à chaque
requête : cette simplicité a un coût de latence et de mémoire. La qualité et
le respect du sens dépendent du modèle ; aucun remplacement lexical naïf ne
sert de pseudo-reformulation.

`server.main` installe `lifecycle.install_shutdown_handlers()` avant de lire
les requêtes. SIGTERM déclenche le déroulement des blocs `finally`, ce qui
arrête et récupère le runtime local avant la sortie normale du worker JSONL.
Le test de cycle de vie attend que la génération HTTP soit effectivement
commencée avant d’envoyer SIGTERM, puis vérifie la disparition du runtime.

Les erreurs comportent un `code` stable : `RUNTIME_MISSING`, `MODEL_MISSING`,
`MODEL_INVALID`, `RUNTIME_FAILED`, `REWRITE_TIMEOUT`, `INFERENCE_FAILED`,
`INVALID_MODE`, `TEXT_TOO_LONG`, `INVALID_RESPONSE`, `EMPTY_RESPONSE`,
`OUTPUT_TRUNCATED`. Les générations interrompues par la limite de tokens ou
contenant un bloc de raisonnement sont rejetées au lieu d’être présentées comme
une reformulation terminée.

Limites d’entrée : 200 000 caractères par analyse, 12 000 par reformulation,
2 000 000 octets par ligne JSONL, recherche lexicale 256 caractères et limite
de résultats entre 0 et 200. Les paramètres invalides, lignes JSON incorrectes,
UTF-8 invalide, clés JSON répétées et constantes non JSON reçoivent une erreur
sans tuer le processus. stdout est réservé aux réponses JSONL.

Les tests de reformulation lancent un vrai sous-processus HTTP local de test
pour couvrir succès, erreurs, chargement, délai de génération et récupération
du processus. Pour ajouter le test d’inférence réel sans téléchargement :

```
SILLAGE_TEST_LLAMA_SERVER=/chemin/llama-server \
SILLAGE_TEST_MODEL_PATH=/chemin/modele.gguf \
python3 -m unittest discover -s engine/tests -p test_rewrite.py -v
```

## Validation effectuée dans cet environnement

Grammalecte a été téléchargé réellement puis exécuté sur des fautes françaises,
avec contrôle des corrections, de la réforme de 1990 et des plages UTF-16 après
emoji, CRLF et accents décomposés. Les tests vérifient aussi le refus d’un fichier
embarqué modifié, les erreurs JSONL et les processus llama.cpp interrompus.

La suite globale a exécuté **57 tests sans échec**, dont l’inférence llama.cpp
réelle ; deux tests du corpus lexical complet ont été ignorés car son import par
l’autre agent était encore en cours. Les 35 tests du périmètre moteur sont donc
exécutés avec le runtime réel activé. Commande utilisée :

```
SILLAGE_TEST_LLAMA_SERVER=/tmp/sillage-llama-cpp/build/bin/llama-server \
SILLAGE_TEST_MODEL_PATH=/tmp/sillage-model-test/qwen2.5-0.5b-instruct-q4_k_m.gguf \
python3 -m unittest discover -s engine/tests -v
```

Après le raccordement des gestionnaires d’arrêt fournis par le parent, les
18 tests ciblés serveur, cycle de vie et runtime fixture passent également.
La suite contient désormais un test supplémentaire d’arrêt par SIGTERM.

Runtime compilé sous Linux depuis le dépôt officiel, commit
`d77256999f211f8c0a5b12d13564f48d685b59e7`. Modèle de test téléchargé depuis
https://huggingface.co/Qwen/Qwen2.5-0.5B-Instruct-GGUF,
fichier `qwen2.5-0.5b-instruct-q4_k_m.gguf`, 491 400 032 octets, SHA-256
`74a4da8c9fdbcd15bd1f6d01d621410d31c6fc00986f5eb687824e7b93d7a9db`.
Ces artefacts de test restent sous `/tmp`, hors de la distribution de Sillage.

Le test réel valide le chargement et l’inférence locale, pas une qualité
linguistique de production. Ce modèle de 0,5 milliard de paramètres a transformé
une demande de confirmation en affirmation dans un essai : il n’est pas validé
pour préserver le sens en production. Le modèle choisi pour l’application devra
être évalué sur des textes français représentatifs. Aucune compilation ni
validation macOS n’a été réalisée ici.
