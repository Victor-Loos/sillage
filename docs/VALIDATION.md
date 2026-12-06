# Validation du dépôt réuni, 28 octobre 2026

Environnement local : Linux x86_64, Python 3.12.3, Node 22.23.1. Swift n'est pas
installé sur cette machine.

## Vérifications exécutées

- Moteur partagé : **250 tests exécutés, 249 réussis, 1 ignoré** dans l'environnement
  préparé. L'inférence réelle du modèle génératif reste facultative et n'est pas
  requise par le serveur. Les tests ajoutés couvrent les chemins source/wheel/bundle,
  les variables d'environnement et les guides avec un répertoire de données vide.
- Serveur : **64 tests réussis** sur les transports HTTP/MCP, la correction réelle,
  Unicode/UTF-16, les versions de texte, les limites, l'authentification et
  l'isolation des requêtes. Le moteur est aussi exécuté sous `python -S` pour
  vérifier son indépendance envers les dépendances web.
- Client navigateur : **40 tests JavaScript réussis**, avec annotations,
  chevauchements, historique local, mode privé et protection multi-onglets.
- Assemblage macOS : **17 tests Python réussis** avec fichiers et commandes de
  construction simulées. Ils vérifient les copies du moteur commun sans serveur,
  la matérialisation des liens, les données externes, le profil préparé du modèle,
  la vérification Python sans téléchargement et la restauration après échec.
  Ces tests ne constituent pas une compilation ou un essai de l'application native.
- Les runtimes macOS arm64 et x86_64 déjà préparés passent leur vérification
  d'architecture et d'intégrité en lecture seule, sans être exécutés sous Linux.
- Wheel et sdist construits ; installation hors checkout avec répertoire de données
  vide : correction, 78 guides et assets web disponibles. Aucun corpus SQLite,
  GGUF ou ancien adaptateur serveur sous le namespace moteur dans la wheel.
- Image Docker `sillage-server:monorepo` construite et testée lors de la migration,
  sous utilisateur non privilégié, en lecture seule et sans réseau externe :
  correction et guides OK. Elle n'a pas été reconstruite après les corrections
  d'audit décrites ci-dessous.
- Serveur local redémarré avec le namespace `sillage_server` et le moteur commun ;
  données existantes reconnues depuis le répertoire externe.

## Corrections après audit

Les sept défauts confirmés ont une correction et une vérification de régression :

- Les protections HTTP et MCP suivent le chemin réellement routé lorsque
  l'application utilise `root_path` ou est montée sous un préfixe. Les tests
  couvrent authentification, origine, JSON, taille des requêtes et en-têtes web.
- Un refus de suppression dans le stockage du navigateur conserve les archives
  et affiche un échec permettant de réessayer. Les préférences refusées restent
  également signalées.
- La découverte du modèle local sépare le dossier des corpus de celui des modèles,
  avec des tests des installations source, wheel et bundle.
- La construction du bundle vérifie les trois bases SQLite avant compilation,
  puis vérifie les copies avant publication. Elle contrôle intégrité, schémas,
  index, provenance et comptages ; un échec préserve le bundle précédent.
- Une réponse de conjugaison arrivée après un changement de vue ne remplace plus
  la nouvelle sélection du dictionnaire.
- Le panneau de conjugaison s'ouvre sur mobile même lorsque la requête échoue.
- Une recherche lexicale mal formée produit `INVALID_PARAMS` (HTTP 400), une
  recherche trop large `SEARCH_TOO_BROAD` (422), et une base indisponible ou
  corrompue `LEXICON_UNAVAILABLE` (503). HTTP et MCP sont couverts.

Les deux scénarios navigateur, `tests/web/workspace.browser.mjs` et
`tests/web/audit-regressions.browser.mjs`, passent dans un vrai navigateur :
annotations, corrections, versions, rechargement, guides, conjugaison, mode privé,
mobile, suppressions refusées puis retentées et navigation pendant une requête.

La vérification complète des corpus réels a réussi en lecture seule :
2 112 393 notices, 6 855 759 mots indexés, 721 031 exemples et 16 481 591
occurrences indexées. Elle a pris environ 286 secondes et 35 Mio de mémoire
résidente maximale sur ce stockage. Ce contrôle est réservé à la construction ;
il ne s'exécute pas au démarrage de l'application.

La wheel et le sdist ont été reconstruits après les corrections. La wheel installée
hors du checkout passe une vérification HTTP avec préfixe et authentification,
ainsi que correction, 78 guides, assets web, rejet des recherches invalides et
découverte du modèle avec des dossiers de données indépendants.

## Copie isolée destinée à la publication

Une copie des fichiers suivis et nouveaux non ignorés a été créée hors du checkout,
avec une racine de données vide et sans environnement/cache de développement.
Les suites moteur, assemblage natif, serveur et JavaScript y ont été exécutées.
Les tests exigeant de grands corpus ou des modèles préparés sont ignorés lorsque
ces ressources sont absentes. Le serveur y corrige et fournit ses 78 guides,
tout en annonçant honnêtement que le lexique est absent.

`tools/check-publication.py` contrôle les fichiers éligibles à Git : aucun corpus,
poids, runtime, environnement local ou lien externe n'est sélectionné. L'historique
Git a également été inspecté : aucun blob de 100 Mio ou plus. `git diff --check`
et les contrôles de syntaxe des scripts passent.

## Limites

`swift test` et `swift build -c release` **n'ont pas été exécutés localement**.
Le workflow GitHub Actions contient un job macOS pour ces deux opérations, mais
son exécution distante n'est pas revendiquée. Une recette AppKit sur Mac, une
signature Developer ID et une notarisation restent nécessaires selon le mode de
distribution. Aucun dépôt distant ni push n'a été créé par cette migration.

Un avertissement Starlette sur l'intégration httpx de son client de test subsiste,
sans échec. Aucun benchmark de charge de production ni audit exhaustif n'est
revendiqué.
