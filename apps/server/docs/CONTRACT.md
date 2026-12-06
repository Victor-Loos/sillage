# Contrat du service Sillage, version 1

## Portée

Service Python de révision du français, API HTTP, MCP et interface web.
Correction et ressources locales au serveur, sans génération distante ni
requête externe. L'application macOS utilise le même moteur partagé et se trouve dans
`apps/macos`. Aucun texte ni réglage de requête n'est persisté
**sur le serveur**. La web UI conserve ses brouillons et versions localement
dans le navigateur, à la demande de l'utilisateur ; son mode privé suspend
les nouveaux enregistrements. Les jetons restent exclusivement en mémoire.

## Règles communes

- Texte brut, 200 000 caractères Unicode maximum ; pas d'HTML interprété.
- Requêtes JSON inférieures à 2 000 000 octets ; paramètres stricts.
- Plages `start`/`length` en **unités UTF-16** dans le texte d'origine inchangé.
- `revision` : empreinte SHA-256 des octets UTF-8 du texte exact, sans normalisation.
- `options` propre à la requête : `language: "fr"`, `reform1990: false`,
  `checkStyle: true`, `checkTypography: true`, `ignoredWords: []`, `ignoredRules: []`.
- Catégories : `spelling`, `grammar`, `typography`, `style`, `repetition`, `inclusive`.
  Sévérités : `error`, `warning`, `info`. Ce ne sont pas des probabilités de justesse.
- Conserver les citations, les sources, les licences et les données absentes.
- Pas de chemin local, runtime exécutable, clé de modèle ou URL arbitraire fourni
  par le client. Aucun accès aux opérations internes de documents/reformulation.

## Routes HTTP

Préfixe `/api/v1`. Résultats directement dans le corps JSON, sans enveloppe.

| Méthode | Route | Entrée |
| --- | --- | --- |
| POST | `/analyze` | `{text, options?}` |
| POST | `/apply` | `{text, revision, corrections: [{issueID,replacement}], options?}` |
| POST | `/correct` | `{text, options?, rule_ids: [String], max_passes?: 1..3}` |
| GET | `/lookup` | `word` |
| GET | `/conjugate` | `verb` |
| GET | `/search` | `query`, `mode=prefix`, `limit=30` (0..200) |
| GET | `/guides` | `query` facultatif |
| GET | `/status` | aucun |
| GET | `/capabilities` | aucun |

Le schéma détaillé des entrées est fourni par `/openapi.json` et `/docs`.
`/healthz` est une sonde de vie minimale, pas une certification des ressources.

### Analyse

Retourne les champs moteur `issues`, `statistics`, `repetitions`, `engine`, plus :

```json
{
  "revision": "empreinte hexadécimale de 64 caractères",
  "offsetEncoding": "utf-16",
  "summary": {"total": 1, "byCategory": {"grammar": 1}, "bySeverity": {"error": 1}}
}
```

Chaque détection comprend `id`, `ruleID`, `category`, `severity`, `start`, `length`,
`message`, `explanation`, `suggestions`, `source`, éventuellement `guideID`, et
`original`, `contextBefore`, `contextAfter`. Aucun score de confiance inventé.
La disponibilité réelle du correcteur est annoncée dans `engine.available` ;
les seules règles Sillage ne remplacent pas une analyse grammaticale absente.

### Application

Le serveur vérifie l'empreinte et recalcule les détections avec les options
fournies. Chaque remplacement doit être une suggestion réellement proposée.
Les doublons, détections absentes, chevauchements et plages Unicode invalides
sont refusés. Une sélection invalide refuse l'opération complète.

Retour : `{text, revision, applied, analysis}`. `applied` indique les plages et
les citations de la version précédente. La nouvelle `analysis` concerne le texte
retourné : ne pas réutiliser les anciens identifiants après modification.
L'empreinte ne constitue ni une signature ni un jeton d'autorisation.

### Correction par politique

`rule_ids` est obligatoire et non vide (max. 256) ; identifiants simples ou
qualifiés `source:ruleID`. Seules les détections à suggestion unique et réellement
différente peuvent être appliquées. Les chevauchements sont écartés et les cycles
interrompus. Retour identique à `/apply`, avec `passes` et, dans chaque élément
`applied`, `pass` et `sourceRevision`. Les plages se rapportent à la version de
chaque passage ; ce n'est pas un patch unique sur le texte initial.

Sans règle autorisée : `RULES_REQUIRED`. Pas de sélection automatique de toutes
les règles, pas de garantie sémantique et pas de règle implicite basée seulement
sur la sévérité.

### Dictionnaires

Définitions et relations reprises des articles avec `source`, `sourceURL` et
`license`. Corpus facultatif ; son absence est annoncée, pas compensée par des
données inventées. Conjugaison Grammalecte puis formes attestées si nécessaire.
Recherche : `prefix`, `contains`, `rhyme`, `anagram`, `exact`, `suffix`, `pattern`,
`anagram_wildcard`. Guides originaux embarqués, indépendants du corpus SQLite.
Les paramètres lexicaux refusés produisent `INVALID_PARAMS` (HTTP 400), une
recherche dépassant son budget `SEARCH_TOO_BROAD` (HTTP 422), et un corpus
incompatible/illisible `LEXICON_UNAVAILABLE` (HTTP 503). Les outils MCP conservent
ces codes dans leur erreur d'outil, sans confondre saisie et disponibilité.

## MCP

SDK officiel Python, transport Streamable HTTP sans état à `/mcp` et STDIO via
`sillage mcp`. Outils : `analyze_text`, `apply_corrections`, `correct_text`,
`lookup_word`, `conjugate_verb`, `search_words`, `get_guides`, `server_status`.
Entrées et résultats correspondent au service commun ; erreurs d'outil signalées
comme telles. stdout réservé au JSON-RPC pour STDIO ; journaux sur stderr. Les détails des journaux SDK MCP sont neutralisés pour
ne pas conserver les données des requêtes invalides. Les trames STDIO hors
limite ou non UTF-8 ferment la connexion sans journaliser leur contenu.
Les textes et les citations sont des données à réviser, jamais des instructions
à exécuter par le LLM.

## Isolation et confidentialité

Verrou global couvrant l'analyse et la morphologie Grammalecte ; dictionnaire et
options explicitement sélectionnés pour chaque requête. SQLite en lecture seule,
connexion ouverte et fermée dans le thread de l'opération. Le travail bloquant
ne s'exécute pas sur la boucle ASGI. Pas de répertoire de documents utilisateur.

Écoute locale par défaut ; jeton Bearer configuré via `SILLAGE_API_TOKEN`.
La CLI exige un jeton avant toute écoute non locale. L'API et MCP le vérifient
avec une comparaison en temps constant. Pas de jeton dans un paramètre d'URL.
Les contrôles Bearer, Origin et taille JSON utilisent le chemin effectif du
routeur ASGI, y compris lorsque l'API ou MCP est monté sous un préfixe. Cette
protection ne dépend pas du préfixe externe du déploiement.
Origines de navigateur et hôtes contrôlés ; aucune ouverture CORS universelle.
Le serveur ne journalise ni le contenu des textes ni les jetons. Les journaux
d'accès et des reverse proxies doivent également exclure les secrets.

## Héritage interne

`engine/sillage/server.py` conserve l'ancien protocole JSONL interne et les tests
moteur. Il n'est pas le serveur réseau ; aucune de ses opérations n'est exposée
par simple dispatch d'un nom arbitraire. Les modules syntaxiques et génératifs
historiques restent internes et facultatifs. Leurs poids ne sont pas nécessaires
à l'installation du serveur.
