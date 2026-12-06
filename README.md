# Sillage

Un outil d'aide à la rédaction en français, avec **un moteur partagé et deux applications** :

- **Serveur** : API HTTP, outils MCP et interface web pour les utilisateurs et les
  assistants qui vérifient leur rédaction.
- **macOS** : application native SwiftUI/AppKit, macOS 14+, éditeur NSTextView,
  dictionnaires et correction hors ligne. Elle embarque le moteur et n'a pas
  besoin du serveur réseau.

Grammalecte 2.3.0 fournit la correction orthographique et grammaticale. Les règles
Sillage ajoutent typographie, style et repères de relecture explicables. Une alerte
n'est pas une certification linguistique ; la parité avec Antidote n'est pas acquise.

## Organisation

```text
engine/
  sillage/                 Moteur Python commun et protocole JSONL natif
  vendor/                  Grammalecte épinglé, sources et licences
  tests/                   Tests linguistiques et du moteur local
apps/
  server/
    sillage_server/        API HTTP, MCP et interface web
    Dockerfile             Image serveur, contexte de construction à la racine
    compose.yaml           Déploiement serveur
  macos/
    Package.swift          Application et bibliothèque Swift
    Sources/               SwiftUI, AppKit et client du moteur local
    Tests/                 Tests Swift
    tools/                 Bundle macOS, Python embarqué et icône
resources/                 Guides, identité, manifests et notices versionnés
resources/models/          Métadonnées du modèle, sans poids GGUF
tools/                     Préparation commune des ressources et vérifications
tests/server/              Tests des interfaces réseau
tests/web/                 Tests du client navigateur
docs/                      Contrats et documentation commune
```

Le code Python linguistique est présent **une seule fois** dans `engine/sillage`.
Les adaptateurs réseau sont dans le paquet `sillage_server` ; ils ne sont pas
nécessaires pour exécuter le moteur local du client natif. Celui-ci exécute le
moteur embarqué en JSONL, le serveur appelle les mêmes fonctions par son service
sans état, et corriger dans l'application macOS ne demande aucun appel réseau. Voir
[ARCHITECTURE.md](docs/ARCHITECTURE.md).

## Contrats

Chaque face du projet a sa fiche de référence :

- [Serveur HTTP et MCP](apps/server/docs/CONTRACT.md) : endpoints et outils,
  versions SHA-256 du texte, corrections sélectionnées, politiques de règles,
  limites et authentification. Aucun chemin arbitraire ni runtime exposé.
- [Client macOS](apps/macos/README.md) : SwiftUI/AppKit, NSTextView, macOS 14+,
  correction locale et dictionnaires hors ligne.
- [Moteur JSONL](docs/ENGINE-PROTOCOL.md) : contrat du transport embarqué et types
  Swift historiques, distinct du transport réseau MCP.

L'historique web reste dans le navigateur, jamais sur le serveur ; les documents
natifs restent dans le stockage local de l'application. Ces mécanismes ne se
synchronisent pas implicitement.

## Lancer le serveur

Python 3.12+. Toutes les commandes suivantes partent de la racine de ce dépôt :

```sh
uv sync --frozen --extra test
uv run sillage serve
```

Ou avec Python et pip :

```sh
python3 -m venv .venv
. .venv/bin/activate
python -m pip install -r requirements.lock
python -m pip install -e '.[test]'
sillage serve
```

Ouvrir **http://127.0.0.1:8000**. Documentation interactive : `/docs` ; MCP
Streamable HTTP : `/mcp`. Le transport local MCP se lance avec `sillage mcp`.

La correction et les 78 guides fonctionnent dès l'installation, sans corpus
externe ni modèle génératif. L'interface propose un texte annoté cliquable,
un dictionnaire en liste/lecture, les guides et un historique local au navigateur.
Les jetons d'accès restent exclusivement en mémoire. Le serveur ne conserve
aucun document et n'appelle aucun modèle externe.

Voir [le guide serveur](apps/server/README.md),
[son contrat](apps/server/docs/CONTRACT.md) et
[son déploiement](apps/server/docs/DEPLOYMENT.md).

## Application macOS

Ouvrir `apps/macos/Package.swift` dans Xcode. Sur un Mac avec Swift installé :

```sh
swift test --package-path apps/macos
swift run --package-path apps/macos Sillage
```

La préparation initiale des corpus, du runtime Python et des modèles est
explicite ; aucun téléchargement n'a lieu au démarrage de l'application.
Le guide [apps/macos/README.md](apps/macos/README.md) donne les commandes exactes.
Le bundle final est assemblé sur Mac avec :

```sh
apps/macos/tools/build-macos.sh
```

Le modèle génératif local reste facultatif. La reformulation via une API
compatible OpenAI exige le choix explicite du fournisseur puis une action de
l'utilisateur ; la clé reste dans le Trousseau macOS. Correction, dictionnaires
et guides restent locaux dans les deux modes. Configuration cible : M1, 16 Go.

## Grandes données à l'extérieur du dépôt

Les sources, guides, licences et manifests sont versionnés. Les corpus SQLite,
archives téléchargées, poids GGUF, runtimes et sorties de compilation ne le sont
pas. Par défaut, les préparations utilisent un dossier `sillage-data` voisin du
dépôt ; son emplacement peut être changé :

```sh
export SILLAGE_DATA_HOME=/chemin/vers/sillage-data
# Facultatif : choisir un autre répertoire de corpus.
export SILLAGE_DATA_DIR=/chemin/vers/corpus
```

Le répertoire externe contient notamment `Resources/`, `Models/`,
`tools/runtime/` et `.cache/`. Ces noms internes sont conservés pour réutiliser
les préparations existantes. Un clone neuf fonctionne sans ce dossier pour la
correction, les guides et l'interface serveur ; les fonctions exigeant les corpus
signalent leur absence. Les outils de préparation permettent de les reconstruire.

Aucun chemin absolu n'a sa place dans le dépôt : ni lien vers un corpus local,
référence à une machine de développement, ni donnée préparée. Tout reste hors de
Git. Voir
[DATA.md](docs/DATA.md).

## Vérifier

```sh
uv run python -m unittest discover -s engine/tests -v
uv run python -m pytest tests/server -q
node --test tests/web/*.test.mjs
swift test --package-path apps/macos
```

`tools/verify.sh` regroupe les contrôles disponibles. La CI vérifie le moteur et
le serveur sur Linux, et les tests Swift ainsi que la compilation native sur
macOS. Une exécution Linux ne valide pas l'interface AppKit.

## Licences

Sillage : **GPL-3.0-or-later** (`LICENSE`, `COPYING`). Grammalecte conserve ses
sources et sa licence dans `engine/vendor`. Guides originaux et corpus
Wiktionnaire : **CC BY-SA 4.0**, attribution et provenance conservées. Les autres
ressources conservent leurs notices propres. Aucun contenu ou actif propriétaire
de Druide n'est inclus. Voir [les fonctions et limites](docs/FEATURES.md).
