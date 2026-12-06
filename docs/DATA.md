# Sources et grandes données

## Ce qui appartient au dépôt

- Code moteur et interfaces.
- Guides, dessins vectoriels, petites notices et licences.
- Manifests épinglant les sources, versions et empreintes.
- Outils reproductibles de préparation.

Les bases SQLite, corpus bruts, poids GGUF, runtimes et caches restent externes.
Le dépôt ne doit pas compter sur un lien symbolique absolu présent sur la machine
de développement.

## Configuration

`SILLAGE_DATA_HOME` choisit la racine externe. Sans configuration, le moteur en
source utilise un dossier `sillage-data` voisin du dépôt. L'arborescence existante
est réutilisée :

```text
sillage-data/
  Resources/       Bases SQLite, archives lexicales et rapports préparés
  Models/          Poids GGUF et notices associées
  tools/runtime/   Python macOS et llama.cpp préparés
  .cache/          Sources et modèles syntaxiques de préparation
```

`SILLAGE_DATA_DIR` permet de choisir les corpus indépendamment de cette racine.
`SILLAGE_MODELS_DIR` peut choisir un autre répertoire de poids. Les ressources
petites embarquées servent de repli pour les guides et manifests lorsqu'aucune
donnée n'a été préparée. Un choix explicite de modèle/runtime invalide ne doit
pas provoquer de repli vers un autre fournisseur.

Le répertoire externe n'est pas une troisième base de code et ne doit pas être
publié comme un dépôt Git. Les corpus peuvent être reconstruits ou distribués
séparément selon leurs licences. Les rapports conservent la provenance ; les
notices lexicales ne sont pas complétées avec des informations inventées.

## Préparation explicite

Depuis la racine du dépôt, les outils `tools/prepare-*.py` préparent le moteur,
le lexique, les index et les modèles. `apps/macos/tools/prepare-python.py` prépare
le runtime Python destiné au bundle natif. Consulter `--help` et la documentation
spécifique avant les préparations volumineuses.

Les vérifications `--verify` et la construction d'un bundle n'effectuent pas de
téléchargement. Les données absentes sont signalées avec les commandes de
préparation nécessaires. Ne pas committer les sorties produites.

Pour Docker, monter le répertoire contenant les bases réelles, pas un répertoire
de liens pointant hors du montage. Exemple :

```sh
SILLAGE_DATA_PATH=/chemin/vers/sillage-data/Resources \
  docker compose -f apps/server/compose.yaml up --build -d
```

Le jeton serveur doit aussi être configuré dans l'environnement.

## Vérification avant distribution

`tools/verify-corpora.py --data-dir PATH` valide les trois bases en lecture seule :
schémas, index requis, comptages réels, provenance commune et `PRAGMA quick_check`.
Le bundle natif refuse les index absents, invalides ou issus d'un autre lexique,
et revérifie les copies avant publication. Ce contrôle complet est réservé aux
préparations et constructions, sans téléchargement ni réparation implicite.
L'option `--timeout-per-database` ajuste le délai pour les supports plus lents.
