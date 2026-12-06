# Exploiter Sillage

## Ressources

Le paquet Python embarque le moteur Grammalecte épinglé, son manifeste, ses
licences et les guides. Il s'installe sans le dépôt source et sans poids de LLM.
Il ne contient pas les corpus SQLite. Un `SILLAGE_DATA_DIR` peut fournir :

- `lexicon.sqlite3` et `lexicon-source.json` pour le dictionnaire ;
- `guides-fr.json` si vous remplacez explicitement les guides embarqués.

Les index `usage.sqlite3` et `explorer.sqlite3` restent disponibles pour les outils
internes mais ne sont pas requis par les huit outils publics initiaux. Monter
les corpus en lecture seule et conserver leurs notices de provenance. Les outils
`tools/prepare-*.py` effectuent les préparations explicitement, jamais au lancement.
Pour construire le lexique voir [LEXICON.md](../../../docs/LEXICON.md).

## Configuration

| Variable | Rôle |
| --- | --- |
| `SILLAGE_HOST` | Adresse CLI, défaut `127.0.0.1` |
| `SILLAGE_PORT` | Port CLI, défaut `8000` |
| `SILLAGE_DATA_HOME` | Répertoire externe de préparation ; défaut `sillage-data` à côté du dépôt source |
| `SILLAGE_DATA_DIR` | Corpus facultatifs ; défaut `SILLAGE_DATA_HOME/Resources` en source si disponible, sinon ressources embarquées |
| `SILLAGE_API_TOKEN` | Jeton Bearer pour API HTTP et MCP ; obligatoire avec CLI non locale |
| `SILLAGE_ALLOWED_HOSTS` | Hôtes autorisés séparés par virgules, sans schéma ni chemin |
| `SILLAGE_DATA_PATH` | Chemin monté par Docker Compose, pas une variable du moteur |

Le jeton de la web UI n'est conservé qu'en mémoire. L'authentification est adaptée
à un service privé ou un accès derrière une passerelle ; aucun compte, OAuth,
ACL par utilisateur ou facturation n'est implémenté.

## HTTPS et reverse proxy

Exposer en HTTPS avec un proxy qui termine TLS, borne les corps à 2 Mo et les
connexions simultanées, applique des limites de débit et des délais. Le service
borne également les requêtes transmises en plusieurs fragments. Pour MCP, le
client doit accepter JSON et `text/event-stream` conformément au protocole, même
si les réponses d'outil courantes sont du JSON.

Conserver le `Host` public et transmettre correctement `X-Forwarded-Proto` pour
que l'origine du navigateur corresponde au schéma HTTPS. Uvicorn ne fait confiance
par défaut qu'aux en-têtes de proxy provenant de loopback ; si le proxy est un
autre conteneur, démarrer via un lanceur ASGI configurant `forwarded_allow_ips`
avec **l'adresse de ce proxy**, et conserver les mêmes contrôles d'authentification
et d'hôte de `create_app`. Ne pas accepter arbitrairement les en-têtes de proxy
venant d'Internet. La web UI reste prévue pour un montage à la racine du domaine. Les contrôles
HTTP/MCP sont également testés avec un `root_path` ou un montage ASGI préfixé ;
le préfixe ne désactive ni l’authentification ni les limites de requête.

Les hôtes loopback restent autorisés pour les sondes de vie, même si un domaine
public est configuré dans `SILLAGE_ALLOWED_HOSTS`.

Les journaux d'accès de la CLI sont désactivés pour éviter de collecter des mots
recherchés dans les query strings. Configurer de même les journaux du proxy.
Ne jamais journaliser les corps des requêtes ni `Authorization`.

## Disponibilité et concurrence

`/healthz` vérifie la vie du serveur, pas la disponibilité du lexique.
`/api/v1/status` annonce les ressources utilisables. Un lexique manquant n'empêche
ni la correction ni les guides. L'absence de moteur grammatical n'est jamais
masquée par des résultats grammaticaux simulés.

Les opérations CPU bloquantes utilisent des threads, mais les états globaux de
Grammalecte imposent une sérialisation par processus. Plusieurs processus peuvent
partager les corpus SQLite en lecture seule. Le transport MCP sans état et
l'absence de documents serveur évitent le besoin d'affinité de session. La mémoire
et le débit réels dépendent des textes et du nombre de processus ; mesurer la
charge avant de dimensionner une installation publique.

Le service n'implémente pas de stockage de textes, de file durable, de gestion de
quotas ni d'annulation dure d'une analyse déjà lancée dans un thread. Des limites
d'admission et des délais au proxy sont nécessaires pour un service très sollicité.

## Construction et test du paquet

Depuis la racine du dépôt :

```sh
uv run python -m build --installer uv
# Installer dist/*.whl dans un environnement séparé puis tester hors du checkout.
```

Le build vérifie les empreintes des fichiers du moteur ; le chargement vérifie
également son manifeste. Le paquet contient le cœur `sillage` et les adaptateurs
`sillage_server`, issus de leurs sources uniques respectives.
Les grandes données, modèles et caches sont exclus de l'image et de la wheel.
La composition démarre un utilisateur non privilégié, monte `/data` en lecture
seule et réserve un petit espace temporaire. Elle publie seulement le port local
8000 de l'hôte ; le reverse proxy est à configurer séparément.

## Journaux MCP et limites de trames

Le SDK MCP peut inclure les arguments reçus dans ses propres erreurs de validation.
Sillage applique une politique ciblée à ses enregistrements de journalisation,
y compris ceux émis par le logger racine depuis le package MCP : le niveau et
l'origine technique restent disponibles, mais le message, les arguments et la
trace d'exception sont masqués avant de parvenir aux handlers. Cette politique
est installée pour HTTP comme pour STDIO et ne modifie pas les autres journaux.

La limite de réponse MCP prend en compte les représentations `content` et
`structuredContent` ensemble et réserve la place de l'enveloppe JSON-RPC. Le
budget utile peut donc être inférieur à celui de l'API HTTP. Une trame STDIO de
2 000 000 octets ou plus (hors LF) ou non UTF-8 ferme la connexion sans analyser
ni journaliser son contenu ; le client doit relancer une session valide.

## Image et composition

Depuis la racine du dépôt :

```sh
docker build -f apps/server/Dockerfile -t sillage-server:local .
docker compose -f apps/server/compose.yaml up --build -d
```

Le contexte de construction est le dépôt, mais `.dockerignore` exclut
l'application native, les tests, les corpus et les caches. Le chemin de données
par défaut de Compose est relatif à `apps/server/compose.yaml` :
`../../../sillage-data/Resources`. Définir `SILLAGE_DATA_PATH` pour une autre
installation. Aucun chemin absolu de la machine de développement n'est requis.
