# Sillage Serveur

Un outil d'aide à la rédaction en français pour les humains et les assistants : **API HTTP,
serveur MCP et interface web**, alimentés par Grammalecte 2.3.0 et les règles
locales de Sillage. Aucun modèle génératif n'est nécessaire pour corriger.

Le LLM rédige, demande une analyse, choisit les suggestions selon le contexte,
puis vérifie sa nouvelle version. Le serveur fournit des détections explicables,
des citations exactes et des modifications contrôlées ; il ne certifie pas le
sens ni la vérité des textes.

## Démarrage

Toutes les commandes ci-dessous s'exécutent à la **racine du dépôt**,
pas dans `apps/server`. Le moteur partagé est dans `engine/sillage` ; les
adaptateurs réseau et l’interface web sont dans `apps/server/sillage_server`.

Python **3.12+**. Depuis ce dossier, avec [uv](https://docs.astral.sh/uv/) :

```sh
uv sync --frozen --extra test
uv run sillage serve
```

Ou avec les outils Python habituels :

```sh
python3 -m venv .venv
. .venv/bin/activate
python -m pip install -r requirements.lock
python -m pip install -e '.[test]'
sillage serve
```

Ouvrir **http://127.0.0.1:8000**. La documentation interactive est à `/docs`, le
schéma à `/openapi.json`, et MCP Streamable HTTP à `/mcp`.

L'analyse grammaticale et les **78 guides** fonctionnent dès l'installation.
Les grands corpus SQLite sont facultatifs et ne sont jamais téléchargés au
lancement. Les corpus restent hors du dépôt, dans `SILLAGE_DATA_HOME/Resources`. Sans eux,
la correction et les guides embarqués restent disponibles.
Pour un autre emplacement :

```sh
sillage serve --data-dir /chemin/vers/corpus
# ou SILLAGE_DATA_DIR=/chemin/vers/corpus
```

## Interface web

- Navigation stable entre Révision, Dictionnaire, Guides et Historique.
- Deux vues du même texte : **Écrire**, puis **Réviser** après une analyse.
  Tous les passages détectés sont surlignés et cliquables ; un panneau affiche
  les suggestions du passage sélectionné. Les chevauchements restent consultables.
- Filtres, parcours précédent/suivant, application d'une suggestion puis réanalyse,
  modification manuelle, annulation, import TXT/Markdown et copie/export.
- Dictionnaire avec liste de notices et lecteur ; liens entre mots et conjugaisons
  consultables par mode et temps. Guides avec catalogue, rubriques et recherche.
- Brouillons enregistrés automatiquement **dans le navigateur** ; versions avant
  révision/correction et restauration depuis l'historique. Jusqu'à 20 textes et
  10 versions par texte, sous un budget de stockage de 1,5 million de caractères
  JSON. Les éléments les plus anciens peuvent être retirés pour respecter ce budget.
- Suppression individuelle ou complète et mode privé pour suspendre les nouveaux
  enregistrements. L'historique est propre à ce navigateur et à cette adresse,
  sans synchronisation avec le serveur. En cas de stockage indisponible, le texte
  reste en mémoire et un message invite à l'exporter.
- Le jeton d'accès reste uniquement en mémoire ; il n'est jamais enregistré dans
  l'historique ni dans les préférences persistantes.

Le texte n'est transmis qu'à ce serveur, sur action de l'utilisateur. Aucun appel
à une API de modèle n'est effectué. Les contrôles restent locaux **au serveur** :
sur un déploiement distant, le texte quitte le navigateur pour le rejoindre.
Les sauvegardes restent dans le navigateur. Effacer les données du site les
supprime ; exporter les textes importants. Voir [WEB-UX.md](docs/WEB-UX.md).

## API HTTP

```sh
curl http://127.0.0.1:8000/api/v1/analyze \
  -H 'Content-Type: application/json' \
  -d '{"text":"Les chat dorment.","options":{"checkStyle":false}}'
```

La réponse contient notamment `revision`, `offsetEncoding: "utf-16"`, `issues`,
`statistics` et `summary`. Chaque détection porte une citation `original`, du
contexte, un `ruleID`, une explication et une liste `suggestions`.

Pour appliquer une suggestion, renvoyer le même texte, ses options et sa
`revision` à `POST /api/v1/apply`, avec
`corrections: [{"issueID": "…", "replacement": "…"}]`. Le serveur recalcule les
détections et refuse les identifiants périmés, les suggestions inventées et les
chevauchements. Il retourne le texte modifié et sa nouvelle analyse.

La correction en lot `POST /api/v1/correct` exige `rule_ids`, une liste explicite
de règles autorisées. Elle retient uniquement les détections à suggestion unique,
évite les chevauchements et limite le traitement à trois passages. **Une
suggestion unique n'est pas une preuve de certitude.** Aucune politique de
correction grammaticale universelle n'est activée implicitement.

Voir [le contrat HTTP et MCP](docs/CONTRACT.md), [le guide des agents](docs/AGENTS-API.md) et
[l'exemple Python exécutable](examples/revise.py).

## MCP

### Transport HTTP

Connecter un client MCP compatible à `http://127.0.0.1:8000/mcp`. Si le serveur
est protégé, fournir `Authorization: Bearer <jeton>` dans le client. Le transport
est Streamable HTTP sans état ; les anciens clients SSE seuls ne sont pas pris
en charge. L'authentification est un jeton configuré côté serveur, pas OAuth.

### Transport STDIO

```sh
uv run sillage mcp --data-dir /chemin/vers/corpus
```

Exemple de configuration d'un client MCP local, en adaptant les chemins :

```json
{
  "mcpServers": {
    "sillage": {
      "command": "/chemin/vers/sillage/.venv/bin/sillage",
      "args": ["mcp", "--data-dir", "/chemin/vers/corpus"]
    }
  }
}
```

Outils : `analyze_text`, `apply_corrections`, `correct_text`, `lookup_word`,
`conjugate_verb`, `search_words`, `get_guides`, `server_status`. Le processus STDIO
réserve stdout au protocole MCP. Il est accessible au client qui le lance ; le
jeton HTTP ne s'applique pas à ce transport local.

## Déploiement

L'écoute par défaut est limitée à `127.0.0.1`. Une écoute sur une autre interface
via la CLI exige `SILLAGE_API_TOKEN`. Fournir ce jeton par votre gestionnaire de
secrets ; ne pas l'inclure dans les URL, les arguments de commande ou Git.

```sh
sillage serve --host 0.0.0.0 --port 8000 --data-dir /data
```

Configurer `SILLAGE_ALLOWED_HOSTS` (noms séparés par des virgules) pour les noms
réellement utilisés. L'API et MCP exigent alors le jeton ; la page d'accueil et
le contrôle de vie `/healthz` restent accessibles sans jeton. Les requêtes de
navigateur d'une autre origine sont refusées. Aucune politique CORS ouverte.

Une image sans corpus ni modèles est fournie :

```sh
docker compose -f apps/server/compose.yaml up --build -d
```

La composition lit `SILLAGE_API_TOKEN` depuis l'environnement et monte le
répertoire `SILLAGE_DATA_PATH` en lecture seule. Le chemin du volume est configurable par
`SILLAGE_DATA_PATH` et relatif au fichier Compose si ce n’est pas un chemin absolu.
Le défaut `../../../sillage-data/Resources` vise le dossier de données voisin du dépôt. Le conteneur tourne
sans privilèges, avec système de fichiers en lecture seule. Ajouter un reverse
proxy HTTPS pour un accès distant et ses limites de débit/temps de requête.
Voir [DEPLOYMENT.md](docs/DEPLOYMENT.md).

Les analyses s'exécutent hors de la boucle réseau, avec verrou global autour des
états de Grammalecte. Les opérations lexicales possèdent chacune leur connexion
SQLite en lecture seule. Pour augmenter le débit, utiliser plusieurs processus
avec leurs propres états moteur. Aucun benchmark de charge de production n'est
encore revendiqué.

## Vérification

```sh
uv run python -m unittest discover -s engine/tests -v
uv run python -m pytest tests/server -q
node --check apps/server/sillage_server/web/app.js
node --test tests/web/*.test.mjs
uv run python -m build
# ou tools/verify.sh
```

Les tests utilisent de vraies erreurs françaises, Unicode/UTF-16, des corpus de
test, l'isolation concurrente, l'API HTTP et le protocole MCP. Les corpus complets
et les modèles facultatifs sont ignorés lorsqu'ils sont absents. Les tests du
moteur historique restent présents ; ses opérations internes de documents et de
modèles ne sont **pas exposées** par le service HTTP ou MCP.

## Applications et moteur partagé

Le dépôt contient également le [client natif macOS](../macos/README.md).
Il embarque le même moteur Python à la construction, avec ses ressources locales,
et reste indépendant du serveur HTTP. Les dépendances FastAPI/MCP ne sont pas
nécessaires au fonctionnement du client natif.

Les corpus et modèles sont préparés hors Git, dans un répertoire configuré par
`SILLAGE_DATA_HOME` (défaut : `sillage-data` à côté du dépôt). `SILLAGE_DATA_DIR`
peut désigner un autre répertoire de corpus. Voir le [README du dépôt](../../README.md).

## Sources et limites

Sillage : GPL-3.0-or-later ; Grammalecte : GPL, notices dans `engine/vendor` ;
guides originaux et corpus Wiktionnaire : CC BY-SA 4.0. Les résultats lexicaux
conservent sources, liens et licences. La couverture dépend des articles : aucun
synonyme, exemple ou sens manquant n'est inventé. Les conventions typographiques,
les conseils stylistiques et les erreurs grammaticales restent distingués.

Voir [l'état des fonctions](../../docs/FEATURES.md) et [LEXICON.md](../../docs/LEXICON.md).
Le service ne prétend pas remplacer la relecture humaine dans tous les contextes
ni atteindre une parité de couverture avec Antidote.
