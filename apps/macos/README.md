# Sillage pour macOS

Outil natif d'aide à la rédaction en français pour **macOS 14+**, SwiftUI et AppKit.
L'éditeur utilise NSTextView ; l'application fonctionne sans serveur réseau et
embarque le même moteur Python que [le serveur Sillage](../server/README.md).
Le moteur est développé uniquement dans [`engine/sillage`](../../engine/sillage).

Correction, dictionnaires, guides et analyse syntaxique restent locaux. La
reformulation est locale par défaut, avec une option API compatible OpenAI après
choix explicite du fournisseur et action de l'utilisateur. Les clés restent dans
le Trousseau macOS, jamais dans les préférences, documents, moteur ou journaux.
Le modèle génératif est facultatif et chargé seulement pendant la reformulation.
Cible : Apple M1, 16 Go de mémoire unifiée.

## Depuis les sources

Toutes les commandes suivantes partent de la racine du dépôt :

```sh
swift test --package-path apps/macos
swift run --package-path apps/macos Sillage
```

Le lancement depuis les sources utilise `engine/sillage/server.py`. Les corpus
sont recherchés dans `SILLAGE_DATA_DIR`, ou dans `SILLAGE_DATA_HOME/Resources`,
ou dans le dossier externe `sillage-data/Resources` voisin du dépôt. Les petites
ressources de `resources/` servent de repli quand les corpus ne sont pas préparés.
Les poids se trouvent dans `SILLAGE_MODELS_DIR`, ou `SILLAGE_DATA_HOME/Models`.
Aucun chemin propre à une machine n'est requis.

Sur Linux, le cœur Swift portable et les outils Python peuvent être vérifiés si
Swift est installé ; cela ne valide ni SwiftUI/AppKit ni le bundle macOS.

## Préparer puis construire sur Mac

Prérequis : Xcode 15.3+, Python 3.12, CMake pour llama.cpp Metal et espace disque
pour les ressources externes. Python est embarqué dans l'application finale.
Les préparations ci-dessous sont explicites et peuvent télécharger leurs sources :

```sh
python3 tools/prepare-engine.py
python3 tools/prepare-lexicon.py --download
python3 tools/prepare-usage-index.py
python3 tools/prepare-lexical-explorer.py
python3 apps/macos/tools/prepare-python.py --arch arm64
python3 tools/prepare-syntax.py --arch arm64 --profile accurate
python3 tools/prepare-syntax.py --arch arm64 --profile balanced
python3 tools/prepare-model.py
SILLAGE_ARCH=arm64 tools/prepare-llama.sh
apps/macos/tools/build-macos.sh
open apps/macos/dist/Sillage.app
```

La construction réutilise les préparations présentes et les **vérifie sans
téléchargement**. Le script fonctionne quel que soit le répertoire courant.
Il compile le package Swift, construit une icône depuis
`resources/Branding/fleuron.json`, matérialise les ressources externes et lance
des analyses avec l'interpréteur du bundle avant de remplacer le dernier bundle.
Les liens symboliques sont déréférencés : l'application produite ne dépend pas
du dossier `sillage-data` de la machine de construction.

Le bundle contient le moteur commun, ses données et ses dépendances natives,
**sans FastAPI, MCP ou interface web**. Le dossier interne `backend/` du bundle
est un détail d'assemblage ; il n'existe qu'une source du moteur dans le dépôt.

Pour un bundle sans poids génératifs ou syntaxiques :

```sh
SILLAGE_INCLUDE_MODEL=0 SILLAGE_INCLUDE_SYNTAX=0 apps/macos/tools/build-macos.sh
```

Les trois corpus préparés restent nécessaires à l'assemblage complet. Le build
vérifie leurs schémas, leur provenance commune, les comptages et l'intégrité
SQLite, avant compilation puis sur les copies qui seront publiées. Ce scan
complet ne s'exécute pas au lancement de l'application et peut prendre plusieurs
minutes sur un stockage lent. `SILLAGE_CORPUS_VERIFY_TIMEOUT` permet d'ajuster le
délai par base, de 1 à 3 600 secondes (600 par défaut). Pour vérifier sans build :

```sh
python3 tools/verify-corpora.py --data-dir /chemin/vers/corpus --timeout-per-database 600
```
 Sans
préparation d'un moteur facultatif, l'application annonce sa disponibilité réelle.
Sur Mac Intel, préparer Python avec `--arch x86_64` et seulement le profil
syntaxique `balanced`. `accurate` est réservé à Apple Silicon.
`SILLAGE_MACOS_OUTPUT` permet de choisir le dossier de sortie du bundle.

Le script produit un bundle de l'architecture ciblée, signé ad hoc pour un usage
local. Une distribution publique exige une signature Developer ID et une
notarisation, à effectuer sur Mac. La CI compile l'interface native mais ne
remplace pas une recette de l'interface sur le Mac cible.

## Documentation

- [Fonctions natives](docs/FEATURES.md), [API de reformulation](docs/API.md),
  [documents enrichis](docs/RICH-DOCUMENTS.md) et [validation native](docs/VALIDATION.md).
- Ressources communes : [lexique](../../docs/LEXICON.md),
  [syntaxe](../../docs/SYNTAX.md), [révision](../../docs/REVISION.md),
  [exploration](../../docs/EXPLORER.md) et [usages](../../docs/USAGES.md).
- [Architecture et installation du dépôt](../../README.md).

Les documents personnels restent dans
`~/Library/Application Support/Sillage/Documents/`. Ils ne sont ni le corpus
linguistique partagé ni des fichiers du dépôt Git.
