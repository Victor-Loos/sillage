# Reformulation locale sur Apple M1, 16 Go unifiés

Le profil `m1-16gb` privilégie la qualité : **Ministral 3 8B Instruct 2512,
Q5_K_M**, distribution GGUF officielle de Mistral AI. Le modèle est multilingue
et inclut le français. Sa model card recommande une température inférieure à
0,1 ; Sillage utilise **0,05**. Ce choix est un candidat pour la reformulation
française, dont la fidélité au sens reste à évaluer sur le Mac cible.

Le 23 octobre 2026, une tentative réelle de relecture du sens avec ces poids et
le llama.cpp épinglé a été exécutée sur l’hôte Linux de développement (7,6 Gio
de RAM, CPU, contexte réduit à 2048, lots 32/32). Le délai de 300 secondes a été
atteint sans rapport exploitable ; le processus a bien été arrêté. De nombreux
défauts de pages et lectures disque ont été observés. Ce résultat ne valide ni
la qualité du modèle 8B ni sa latence sur M1/Metal. Il est conservé comme limite
de validation, sans modifier le profil de production 8192 tokens / Metal.
La commande reproductible est :

```bash
python3 tools/evaluate-deep-analysis.py --skip-syntax --with-meaning --case contradiction --context-size 2048 --runtime /chemin/llama-server
```

Source primaire : [model card officielle à la révision retenue](https://huggingface.co/mistralai/Ministral-3-8B-Instruct-2512-GGUF/blob/0102285ad796bd99af90f58de616092e5630e970/README.md).
Les tailles et SHA-256 proviennent des métadonnées LFS du
[dépôt officiel épinglé](https://huggingface.co/api/models/mistralai/Ministral-3-8B-Instruct-2512-GGUF/revision/0102285ad796bd99af90f58de616092e5630e970?blobs=true).

## Poids et provenance

- Dépôt : `mistralai/Ministral-3-8B-Instruct-2512-GGUF`.
- Révision : `0102285ad796bd99af90f58de616092e5630e970`.
- Qualité, par défaut : `Ministral-3-8B-Instruct-2512-Q5_K_M.gguf`,
  **6 059 268 512 octets** (environ 5,64 Gio), SHA-256
  `7a5454127ec772e2389f0e71a77fedb88b83d4366d8a69facd0cfd0898f04d35`.
- Variante légère : `Ministral-3-8B-Instruct-2512-Q4_K_M.gguf`,
  **5 198 911 904 octets** (environ 4,84 Gio), SHA-256
  `33e7a72cf5e6e2cfc2f2847075acc013d68bba023e35310cef86b5cf8fdca761`.
- Licence déclarée : **Apache-2.0**, texte complet joint. Le README officiel
  intégral et la notice de provenance sont conservés dans `Models/`.
  Le dépôt GGUF à cette révision ne comporte pas de fichier NOTICE ou LICENSE
  séparé ; la copie Apache est celle référencée par la model card, vérifiée par
  SHA-256. Les poids et le README ne sont pas modifiés par Sillage.
- URL des poids :
  `https://huggingface.co/mistralai/Ministral-3-8B-Instruct-2512-GGUF/resolve/0102285ad796bd99af90f58de616092e5630e970/<nom-du-fichier>`.

La reformulation utilise seulement le modèle de texte. Aucun projecteur de
vision, modèle BF16 ou autre quantification n’est téléchargé implicitement.
Un SHA-256 épinglé assure l’identité des fichiers ; il n’est pas une signature
indépendante de l’éditeur.

## Préparation explicite

Depuis la racine du dépôt, Python 3.10+ et bibliothèque standard :

```bash
python3 tools/prepare-model.py
python3 tools/prepare-model.py --verify
```

La première commande télécharge le Q5 et les notices dans `Models/`, puis écrit
`Models/model-manifest.json` et `Resources/model-profile.json`. Un fichier
existant est entièrement revérifié. Un fichier existant corrompu est refusé :
le retirer explicitement avant de recommencer. Prévoir au moins 6,1 Go libres
pour Q5, en plus des autres ressources et de la copie destinée au bundle.
Les poids GGUF et les transferts temporaires sont ignorés par Git.

Le transfert utilise des buffers de 1 Mio, jusqu’à cinq tentatives et une
reprise HTTP `Range` depuis `<modèle>.part`. Le délai réseau de 60 secondes
porte sur les opérations réseau ; ce n’est pas une limite globale de transfert.
Si le serveur ignore `Range`, le fichier temporaire est recommencé depuis zéro.
Un `Content-Range` incohérent est refusé. L’intégralité du fichier, y compris
la partie reprise, est contrôlée : taille exacte, SHA-256 et présence de
l’en-tête `GGUF`. La publication sous le nom final se fait par renommage
après ces contrôles. Une reprise altérée échoue et est supprimée. Une coupure
réseau conserve les octets reçus pour une invocation suivante. Un verrou évite
deux préparations simultanées dans le même répertoire.

La commande `--verify` n’accède jamais au réseau, ne modifie aucun fichier et
contrôle poids, notices et manifeste contre les constantes épinglées de l’outil.
La vérification du SHA-256 lit les 6 Go : elle est destinée à la préparation et
au contrôle du bundle, pas à chaque affichage du statut dans l’application.

Pour une autre destination ou des poids déjà acquis :

```bash
python3 tools/prepare-model.py --models-dir /chemin/Models --profile /chemin/Resources/model-profile.json
python3 tools/prepare-model.py --model-file /chemin/Ministral-3-8B-Instruct-2512-Q5_K_M.gguf
```

L’import local effectue les mêmes vérifications ; des notices absentes doivent
encore être téléchargées pendant cette préparation. Un répertoire dont les
notices sont déjà présentes et validées peut être préparé hors ligne.

La variante légère est un choix explicite ; elle conserve Q5 sur disque et
remplace le profil actif et le manifeste par ceux de Q4 :

```bash
python3 tools/prepare-model.py --variant Q4_K_M
python3 tools/prepare-model.py --variant Q4_K_M --verify
```

## Profil du moteur

Le backend lit `data_dir/model-profile.json` une fois à sa création. Les valeurs
par défaut sûres s’appliquent si le fichier ou certains champs manquent :

- `id` : `m1-16gb` ; `modelFile` : nom du Q5 officiel.
- `contextSize` : **8192**, validation entre 1024 et 8192 tokens. Ce contexte
  contient instructions, entrée et sortie ; il n’utilise pas le contexte maximal
  annoncé par le modèle.
- `batchSize` : **256**, `microBatchSize` : **128** ; bornes respectives 16–512
  et 16–256, avec micro-batch au plus égal au batch.
- `timeoutSeconds` : **300**, délai total de chargement et génération ; valeur
  positive et finie, au plus 600 secondes. L’argument Python `timeout` prime
  sur `SILLAGE_REWRITE_TIMEOUT`, qui prime sur le profil.
- `temperature` : **0.05**, nombre fini entre 0 et 1.
- `acceleration` : `metal`. Sur **macOS arm64**, le runtime compilé avec Metal
  reçoit `--n-gpu-layers 99` ; llama.cpp choisit son périphérique Metal local.
  Sur les autres plateformes, ou avec `acceleration: "cpu"`, la valeur est 0.
- Une seule séquence, au plus huit threads CPU ; les buffers sont bornés par
  les batchs indiqués. La sortie reste bornée à 4096 tokens et au plus à la
  moitié du contexte.
- `estimatedMemory` : poids réels, cible de 16 Gio unifiés, estimation **8–11
  Gio pour le processus Q5** avec contexte 8192, `measured: false` ; Q4 estime
  7–11 Gio. Ces fourchettes sont des budgets prudents, pas des mesures. Le
  système, l’éditeur et les autres applications consomment aussi de la mémoire.
- `provenance` : dépôt, révision immuable, quantification, URL, taille,
  SHA-256, licence et URL de la model card.

Un profil mal formé, trop volumineux, avec clés répétées, nombres non JSON ou
paramètres hors limites est ignoré dans son ensemble. Le statut signale ce
repli ; le worker JSONL reste disponible. `modelFile` ne peut pas désigner un
chemin relatif ou absolu hors du répertoire des modèles. La validation du profil
n’effectue aucun accès réseau et ne prétend pas charger le GGUF.

L’ordre de sélection du modèle est : `params.modelPath` explicite, dernier
modèle sélectionné avec succès pour ce worker, `SILLAGE_MODEL_PATH`, puis
`data_dir.parent/Models/<modelFile>`. Le statut peut ainsi trouver le modèle
embarqué sans paramètre. Un chemin explicite absent ou invalide donne une
erreur, sans substitution silencieuse. `available: true` signifie seulement
runtime exécutable et en-tête GGUF lisible ; le chargement vérifie la
compatibilité réelle, pas le statut.

Les requêtes et réponses du protocole existant restent identiques. Le processus
llama-server reste privé, lié à `127.0.0.1`, avec `--offline`, `--no-webui`,
variables `LLAMA_ARG_*` retirées et proxies ignorés. Il est arrêté et récupéré
après chaque requête, y compris erreur, timeout ou SIGTERM du worker. Aucun
texte ne part sur un fournisseur externe et aucun téléchargement n’est lancé
par le backend de l’application.

## Raccordement par le parent

Le profil doit être copié dans le `data_dir` transmis au backend. Avec le layout
actuel du bundle, les destinations attendues sont :

```text
Sillage.app/Contents/Resources/Resources/model-profile.json
Sillage.app/Contents/Resources/Models/Ministral-3-8B-Instruct-2512-Q5_K_M.gguf
Sillage.app/Contents/Resources/Models/model-manifest.json
Sillage.app/Contents/Resources/Models/README.upstream.md
Sillage.app/Contents/Resources/Models/LICENSE-2.0.txt
Sillage.app/Contents/Resources/Models/NOTICE.txt
```

La préparation du runtime Metal, la copie des modèles dans le bundle,
l’auto-détection de chemin par le client et son délai de **360 s** sont intégrés
par le parent. Ne pas embarquer `*.part` ni `prepare.download`. Ces éléments
ne sont pas implémentés par cette modification du backend.

## Validation et limites

Le Q5 a été téléchargé réellement sous Linux, avec taille, SHA-256, notices et
en-tête GGUF vérifiés (version 3, 309 tenseurs, 53 métadonnées). Le Q4 est épinglé et supporté par l’importeur ; il n’a
pas été téléchargé dans cette préparation. **Aucune inférence du 8B n’est
lancée sur ce Linux de 7,6 Gio**, afin d’éviter un épuisement de la mémoire.

Tests sans téléchargement :

```bash
python3 -m unittest discover -s engine/tests -p test_model_preparation.py -v
python3 -m unittest discover -s engine/tests -p test_rewrite.py -v
```

Les transferts HTTP réels de petites fixtures couvrent reprise, coupure,
nouvelle tentative, serveur ignorant Range, plage incorrecte, corruption,
taille, SHA-256, signature GGUF, publication et vérification hors ligne.
Les fixtures de runtime vérifient les arguments transmis, les profils valides
et invalides, les priorités, les paramètres de génération et le nettoyage.
La simulation macOS arm64 valide le choix des arguments Metal ; elle n’exécute
pas Metal sous Linux.

Pour vérifier le protocole et l’inférence réelle sans le 8B :

```bash
SILLAGE_TEST_LLAMA_SERVER=/tmp/sillage-llama-cpp/build/bin/llama-server \
SILLAGE_TEST_MODEL_PATH=/tmp/sillage-model-test/qwen2.5-0.5b-instruct-q4_k_m.gguf \
python3 -m unittest discover -s engine/tests -v
```

Ce petit Qwen valide le transport et le cycle de vie ; il ne valide pas la
qualité linguistique de Ministral. Aucun débit, pic de mémoire ou délai M1
n’a été mesuré ici. Restent à réaliser sur le Mac cible : chargement réel de
Ministral, contrôle Metal, pic de mémoire et latence avec contexte 8192,
fermeture pendant une génération, puis évaluation des six modes sur des
textes français comportant négations, nuances, noms, nombres et faits. Une
proposition peut changer le sens et doit être relue. Les limites existantes
de 12 000 caractères et le refus des sorties tronquées sont conservés ; une
entrée très dense peut dépasser le budget de tokens et nécessiter un passage
plus court. Aucune compilation ni validation macOS n’est revendiquée ici.

Résultats de cette préparation : **79 tests Python réussis**, aucun ignoré,
dont l’inférence du petit Qwen et l’arrêt SIGTERM ; les 13 tests de préparation
et les 14 tests de reformulation sont inclus. `prepare-model.py --verify`
réussit sans réseau. Un appel JSONL réel `status` avec le runtime Linux existant
retrouve le Q5 dans `Models/`, sans chargement du modèle. `swift test` a été
tenté mais n’a pas pu démarrer : `swift` est absent de cet environnement.
