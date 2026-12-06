# Analyse syntaxique française locale

Le moteur utilise **spaCy 3.8.7** et Python **3.12**, avec deux profils explicites :
**accurate**, par défaut, charge **fr_dep_news_trf 3.8.0** (CamemBERT) ;
**balanced** charge **fr_core_news_md 3.8.0**, plus rapide
(CPython embarqué **3.12.15**, distribution python-build-standalone **20261021** ;
hôte Linux d’essai **3.12.3**).
Il effectue réellement la tokenisation, la catégorisation grammaticale, la
morphologie, la lemmatisation et l’analyse de dépendances. Aucun résultat de
secours n’est inventé lorsque les poids ou le runtime sont absents.

## Choix du modèle et provenance

Les deux [modèles officiels](https://github.com/explosion/spacy-models/releases)
sont distribués sous **LGPL-LR**, sans clause non commerciale, et exécutés sur CPU.
spaCy est sous MIT. Les notices exactes de la roue sont conservées dans
`resources/Syntax-Licenses/`, avec les licences des corpus sources : UD French
Sequoia v2.8, WikiNER, spaCy lookups et vecteurs fastText Explosion. Les licences
des bibliothèques restent dans les répertoires `*.dist-info` embarqués.

Les [métadonnées officielles md](https://github.com/explosion/spacy-models/blob/master/meta/fr_core_news_md-3.8.0.json)
annoncent POS 97,13 %, morphologie exacte 96,36 %, UAS 89,64 %, LAS 85,87 %,
lemmes 91,24 %. Il s’agit des évaluations des auteurs sur leurs données, pas
d’une mesure sur des documents Sillage ni d’une garantie par phrase.
Le profil [accurate / CamemBERT](https://github.com/explosion/spacy-models/blob/master/meta/fr_dep_news_trf-3.8.0.json)
annonce POS **98,93 %**, morphologie **98,16 %**, UAS **94,96 %**, LAS **92,82 %**
et lemmes **91,74 %**. Il est choisi pour la qualité : le worker libère toute sa
mémoire avant que le modèle sémantique 8B ne démarre. Ces scores publiés par
l’éditeur ne constituent pas une mesure sur les documents Sillage ni une parité
Antidote. Le profil balanced conserve une préparation et une sélection explicites.

La pile accurate ajoute **spacy-curated-transformers 0.3.1**, **curated-transformers
0.1.1**, **curated-tokenizers 0.0.9**, **Torch 2.6.0**, SentencePiece 0.2.0 et
Protobuf 3.20.3. Les dépendances déclarées dans la roue du modèle sont respectées.
Linux emploie la roue officielle **2.6.0+cpu**, sans CUDA/NVIDIA/Triton ; Apple
Silicon la roue macOS arm64 de PyPI. Les 12 ajouts transitifs sont épinglés,
avec les 42 roues initiales, dans le manifest schéma 2. Les versions et sommes
balanced de la première préparation restent inchangées.

Support de cette pile CPython 3.12 / NumPy 2 :

- **Linux x86_64** : accurate et balanced exécutés réellement ici ; les
  plateformes et ABI exacts sont inscrits dans les noms de roues du manifest.
- **macOS 14+ arm64** : les deux profils et leurs vraies roues sont préparés ;
  exécution native, signature et performances à vérifier sur Mac. Utiliser un
  CPython **arm64 natif**, pas un Python Intel sous Rosetta.
- **macOS 14+ x86_64** : **balanced uniquement** pour ce verrouillage.
  [Torch 2.6.0](https://pypi.org/pypi/torch/2.6.0/json) ne publie aucune roue
  macOS x86_64 cp312. D’anciennes versions Intel existent, mais ne font pas
  partie de cette pile Torch 2.6 / NumPy 2 validée. Une préparation accurate
  sur Intel échoue explicitement avant téléchargement ; elle ne choisit pas md.

La roue accurate fait **397 740 844 octets**, SHA-256
`df243e539bbc365390744a411aa574fb03eb2ee2f948cf6149ad722c59ab419b` ;
le modèle installé fait **453 463 585 octets**. La configuration, les poids et
le tokenizer restent ceux de l’éditeur. **`transformer/model` contient l’encodeur
CamemBERT et son tokenizer SentencePiece sérialisés** ; aucun dossier HF ou
poids `camembert-base` supplémentaire n’est nécessaire. `spacy.load/from_disk`
les restaure directement. Les chargeurs HF dans la section amont `[initialize]`
servent à l’entraînement : Sillage n’appelle jamais `nlp.initialize()`.
La seule surcharge de configuration réduit le lot de fenêtres de 384 à **4**
pour borner les activations CPU, sans modifier fenêtre 168, stride 128 ni poids.

Les notices propres au modèle précis sont `fr_dep_news_trf-LICENSE` et
`fr_dep_news_trf-LICENSES_SOURCES` dans `resources/Syntax-Licenses/`. Elles
conservent Sequoia (LGPL-LR), les lookups (MIT) et CamemBERT (MIT, Inria/Facebook).
Les notices exactes des ajouts, dont celles des composants intégrés à Torch,
sont également conservées ; `provenance.json` donne les URL et empreintes.

La roue balanced fait **45 836 173 octets**, SHA-256
`8a70d090a54ef77525c3ffa6a6195b9d365f2cf369ae1cd84ede93f3d709079e`.
Les fichiers décompressés occupent **65 143 254 octets**. Ils restent inchangés ;
`ner` et `senter` sont exclus au chargement, car les dépendances fournissent
déjà les phrases et l’application n’utilise pas les entités nommées.

`resources/syntax-manifest.json` épingle les URL, versions, tailles et SHA-256
de tous les artefacts : deux modèles, pip de préparation, 42 roues de base par plateforme
(`linux-x86_64`, `macos-arm64`, `macos-x86_64`, ABI CPython 3.12), plus les
12 roues accurate sur les deux plateformes compatibles. Le préparateur
n’effectue aucune résolution flottante. `typer` et `typer-slim` partagent la
version 0.16.0, avec Click 8.2.1, afin de conserver une interface compatible
avec spaCy 3.8.7. Les paquets ne sont jamais installés dans le Python système.

## Préparation explicite

Depuis la racine du dépôt, avec Python **3.12** :

```bash
python3 tools/prepare-syntax.py --profile accurate --smoke
python3 tools/prepare-syntax.py --profile balanced --smoke
python3 tools/prepare-syntax.py --profile accurate --verify --smoke
python3 tools/prepare-syntax.py --profile balanced --verify --smoke
python3 -m unittest discover -s engine/tests -p test_syntax.py -v
```

La première commande télécharge les archives vérifiées, crée
`.cache/syntax/venv` et installe les paquets isolément. Elle fonctionne aussi
sur Debian sans `ensurepip`, grâce à une roue pip épinglée. Les poids sont dans
`.cache/syntax/models/accurate` et `.cache/syntax/models/balanced`, les archives
dans `.cache/syntax/downloads`. Les modèles coexistent. Le répertoire initial
`.cache/syntax/model` reste intact et lisible uniquement comme ancien modèle
balanced ; accurate ne le consulte jamais.
`--offline` reconstruit exclusivement depuis ces archives ; `--verify` ne fait
aucun téléchargement et vérifie chaque fichier préparé. `--model-dir PATH`
choisit la destination des poids du profil demandé. Ne préparez pas le runtime
pendant une analyse. Le runtime commun conserve les ajouts accurate lorsqu’on
prépare ensuite balanced : le reçu schéma 2 décrit l’union des roues installées,
`analysisProfiles` désigne les capacités du runtime. Les reçus schéma 1 restent
vérifiables pour balanced et sont sauvegardés à l’identique dans
`.cache/syntax/receipts/PLATEFORME/` lors d’une préparation qui les migre.
Toutes les archives et l’installation temporaire sont vérifiées avant de
remplacer les fichiers du runtime ; le modèle est publié par renommage après
vérification. Une erreur de copie ou de vérification restaure les fichiers et
le reçu précédents ; les fichiers étrangers au reçu restent préservés.
`--verify` vérifie aussi les ajouts conservés du runtime partagé.

Les répertoires `.cache/` et `tools/runtime/` sont déjà ignorés par Git. Ne
committez ni modèles, ni archives, ni environnements Python. Si vous choisissez
`resources/Syntax/models/PROFIL` comme destination locale, ce chemin est déjà
ignoré par Git ; le manifest et les notices doivent
rester suivis.

## Intégration dans le bundle macOS

Le préparateur peut installer les **vraies roues Mac** depuis Linux, dans les
runtimes CPython du dépôt. Cette opération n’exécute pas ces binaires Mac.
Apple Silicon dispose désormais des 54 roues du profil précis ; Intel conserve
les 42 roues balanced. Les bibliothèques Torch, notamment `torch/lib/*.dylib`
et `libomp.dylib`, doivent rester dans l’arborescence de la roue. Ne pas copier
seulement les `.so` ni supprimer les fichiers de données ou `dist-info`.
L’inspection des commandes Mach-O sous Linux compte **101 bibliothèques**
Apple Silicon (dont deux universelles), contre 87 pour Intel balanced. Toutes
possèdent la tranche cible ; leurs chemins de chargement se résolvent vers des
bibliothèques système ou des fichiers inclus dans les roues. Le contrôle du
chargeur et la signature sur Mac restent requis.

Préparer l’architecture choisie avant l’assemblage du bundle :

```bash
python3 apps/macos/tools/prepare-python.py --arch arm64
python3 tools/prepare-syntax.py --arch arm64 --profile accurate
python3 tools/prepare-syntax.py --arch arm64 --profile balanced
python3 tools/prepare-syntax.py --arch arm64 --profile accurate --verify
python3 tools/prepare-syntax.py --arch arm64 --profile balanced --verify
```

Pour Intel, utiliser `--arch x86_64 --profile balanced` explicitement.
Le paramètre de profil côté moteur doit alors être `balanced` : l’absence
d’accurate n’autorise pas un repli automatique. Les dépendances sont installées dans
`tools/runtime/ARCH/python/lib/python3.12/site-packages`. Le script d’assemblage
`tools/build-macos.sh` copie ce runtime dans `Contents/Resources/python/`,
vérifie la syntaxe **après** `prepare-python.py`, puis copie les poids
**avant** la signature du bundle :

```bash
# Apple Silicon : appeler ces commandes pour accurate puis balanced.
# Intel : uniquement balanced. syntax_profile est explicite pour chaque appel.
"$python_bin" tools/prepare-syntax.py --arch "$arch" --profile "$syntax_profile" --verify
mkdir -p "$app/Contents/Resources/Resources/Syntax/models/$syntax_profile"
rsync -a --delete --exclude '__pycache__' --exclude '*.pyc' \
  ".cache/syntax/models/$syntax_profile/" \
  "$app/Contents/Resources/Resources/Syntax/models/$syntax_profile/"
```

Les notices de `resources/Syntax-Licenses/` et le manifest sont déjà inclus par
la copie générale de `resources/`. Conserver aussi les `dist-info` Python :
ils contiennent les licences transitives. Le bloc existant de signature doit
signer les `.so` et `.dylib` ajoutés avant de signer le bundle entier.

L’opération `syntax` est raccordée au serveur et le script d’assemblage teste
chaque profil embarqué avec le Python du bundle. Pour refaire ce contrôle sur
le **Mac de l’architecture cible**, sans réseau :

```bash
env -u PYTHONHOME -u PYTHONPATH PYTHONNOUSERSITE=1 \
  apps/macos/dist/Sillage.app/Contents/Resources/python/bin/python3 \
  apps/macos/dist/Sillage.app/Contents/Resources/backend/sillage/server.py \
  --data-dir apps/macos/dist/Sillage.app/Contents/Resources/Resources \
  --request '{"id":"syntax-smoke","op":"syntax","params":{"text":"Le chat mange une souris."}}'
codesign --verify --deep --strict apps/macos/dist/Sillage.app
```

Le résultat doit avoir `available: true`, `mange` comme racine, `chat` lié à
`mange` par `nsubj`, `souris` par `obj`. Vérifier aussi `otool -L`, le chargement
des bibliothèques natives, la signature et les clics dans NSTextView. Les roues
Mac et leur architecture ont été inspectées sous Linux ; **leur exécution,
SwiftUI/AppKit, la RAM et les performances sur M1 restent à valider sur Mac**.
La compilation de `SillageCore` et l’analyse syntaxique Swift de la branche
macOS ont été réalisées sous Linux, sans contrôle de types par les SDK Apple.

Tailles vérifiées (octets, fichiers inscrits aux reçus, hors CPython, modèles
et bytecode produit ultérieurement par Python) :

- **accurate Apple Silicon**, 54 roues : **99 141 103** compressés,
  **407 324 229** installés. Ce total contient les 42 roues balanced.
- **accurate Linux x86_64**, 54 roues CPU : **266 179 065** compressés,
  **979 034 871** installés.
- **balanced Intel**, 42 roues : **28 977 733** compressés,
  **96 449 025** installés.
- **balanced seul Apple Silicon**, 42 roues : **21 354 232** compressés,
  **72 624 380** installés, tels que mesurés à la première préparation.

Les deux modèles ajoutent **518 606 839 octets** lorsqu’ils sont embarqués
ensemble. Le partage du runtime évite de dupliquer les paquets communs ;
Torch est importé par Thinc même pour balanced si ses ajouts sont installés.
Les modèles ne restent jamais chargés entre deux requêtes.

Essai Linux réel sur dix phrases (relative, passive, complétive, concessive,
infinitives, emoji et accents décomposés), caches HF/Torch vides, audit réseau
actif, un thread CPU, chargement et arrêt compris : **20,92 s** pour accurate,
pic RSS **2 440 016 Kio** ; **13,95 s** pour balanced avec le runtime partagé,
pic RSS **663 240 Kio** (`/usr/bin/time -v`). Ces relevés uniques sur un hôte
partagé ne prédisent ni RAM ni temps sur M1.
Les JSON et relevés bruts sont dans `.cache/syntax/comparison-{accurate,balanced}.json`
et `.cache/syntax/benchmark-{accurate,balanced}-linux.log`.

Dans « La décision que le maire a prise surprend les habitants », accurate relie
`prise` à `décision` par `acl:relcl` ; md la relie à `surprend` par `nsubj`.
Dans « Bien qu’il pleuve, nous sortirons quand tu arriveras », accurate marque
`il` comme `expl:subj`, md comme `nsubj`. Dans « Elle lui demande de partir sans
faire de bruit », accurate relie `faire` à `partir` par `advcl`, md à `demande`
par `xcomp`. Les deux analysent correctement la passive « Les enfants ont été
récompensés par leur professeur ». Ce sont des cas de régression ciblés, pas
un score global ou une promesse d’absence d’erreurs.

## API et plages

`analyze_syntax(text: str, data_dir=None, profile: str = "accurate") -> dict` dans `engine/sillage/syntax.py`
conserve le même résultat public pour les deux profils. Le paramètre `profile`
vaut `accurate` ou `balanced` ; une valeur inconnue est une erreur
`SyntaxAnalysisError / INVALID_PARAMS`. Le serveur JSONL `syntax` et son client
Swift sont intégrés séparément ; transmettre explicitement le profil choisi
pour proposer balanced, notamment sur Intel. Les types Swift
publics `SyntaxResult`, `SyntaxSentence`, `SyntaxToken` sont `Codable`, `Sendable`
et `Hashable`. La vue native s’utilise ainsi :

```swift
SyntaxTreeView(result: result, select: { range in
    // Transmettre range à l’éditeur si le texte analysé est encore courant.
})
```

Le résultat a exactement la structure suivante :

```text
{available:Bool, engine:String, model:String?, message:String?, sentences:[
  {id:Int, start:Int, length:Int, text:String, tokens:[
    {id:Int, form:String, lemma:String, upos:String, xpos:String,
     features:String, head:Int, relation:String, start:Int?, length:Int?}
  ]}
]}
```

Les IDs de phrases commencent à 0 ; ceux des tokens à 1 dans chaque phrase.
`head` est un ID local ; 0 désigne la racine, dont la relation devient `root`.
Les autres relations sont celles du modèle, sans réinterprétation. `xpos` est
le tag réellement fourni par spaCy ; ce modèle français le laisse souvent égal
à `upos`. Les champs morphologiques sont ceux de spaCy (`Gender=Masc|…`) ; `_`
signale l’absence de données. L’interface traduit les catégories, relations et
traits connus et conserve les codes consultables.

Toutes les plages de phrases et tokens sont **absolues en UTF-16**, dans la
chaîne d’entrée inchangée. Il n’y a aucune normalisation NFC, segmentation
approximative ni recherche par sous-chaîne. Les accents décomposés et les emoji
conservent donc leurs positions. Le tokenizer officiel garde généralement `au`
et `du` comme unités uniques ; le moteur ne crée pas de décomposition UD
supplémentaire. Si un token analysé n’a pas de correspondance exacte avec la
source, `start` et `length` valent `null`. Ne pas transformer son lemme en plage.

La vue affiche les arbres par tête, les lemmes, les traits et les relations.
Les mots et leurs têtes sont cliquables lorsqu’une plage existe. Le contrôleur
doit invalider un résultat lorsque le texte change et, s’il analyse un extrait,
ajouter son décalage UTF-16 à toutes les plages avant de les sélectionner.

## Bornes et comportement hors ligne

Le module n’importe pas spaCy au lancement du moteur général. Il lance un
processus CPU à la demande, un seul à la fois, et libère les poids et les
bibliothèques natives à sa fin. Limites : **12 000 unités UTF-16**, **4 000 tokens**,
**512 phrases**, **120 secondes accurate** ou **45 secondes balanced**,
chargement et inférence compris. Le délai du client doit laisser une marge
(**180 secondes** pour la requête syntaxique). Un dépassement
de longueur produit une erreur `SyntaxAnalysisError`, code `INVALID_PARAMS`,
message français. Une absence de ressources, incompatibilité, erreur ou
expiration donne `available:false`, un message français et aucune phrase
factice. Les ressources sont reprises aussi lors de l’arrêt du serveur.

Dans l’application, `LocalEngineClients.syntax` possède sa propre connexion
JSONL. L’attente du worker spaCy ne bloque ainsi pas la file de correction,
des dictionnaires et des guides. Cette connexion est paresseuse ; le processus
de contrôle reste léger entre les requêtes et les poids du parseur restent
confinés au worker éphémère. L’arrêt de l’application attend aussi ce client.

Le processus impose un seul thread BLAS/OpenMP/Torch. Le budget CPU accurate
est de **110 secondes** (limite dure 115) ; balanced garde **35/40 secondes**.
Sous Linux uniquement, la limite d’espace d’adressage virtuel est de **8 Gio
accurate**, **4 Gio balanced**, pour permettre les réservations de Torch dans
le runtime partagé. Ce n’est pas une mesure de RAM résidente. macOS
emploie de grandes réservations d’adresses virtuelles : il n’y a pas de plafond
RAM dur annoncé sur Mac. Les longueurs et le délai bornent le travail ; la
consommation réelle doit être mesurée sur M1.

`HF_HUB_OFFLINE`, `TRANSFORMERS_OFFLINE`, `HF_DATASETS_OFFLINE` valent 1,
la télémétrie HF est désactivée et un audit Python interdit DNS, création de
sockets IP, connexions TCP et envois UDP du worker. CPU uniquement, aucun GPU
CUDA/MPS n’est sélectionné. Aucun appel au hub, au téléchargeur spaCy ou à une API n’existe dans
le chemin d’analyse. Les téléchargements appartiennent uniquement à l’outil
de préparation.

La suite syntaxique exécute **23 tests**, tous réussis sous Linux avec les deux
modèles préparés. Les tests couvrent les deux vrais parseurs, leur comparaison sur des
clauses françaises, les têtes et relations attendues,
l’absence de cycles, les plages réelles avec contractions/accents décomposés/
emoji, l’absence de chaque profil, les profils inconnus, l’interdiction du repli
accurate vers md, les reçus anciens et conservés, le refus d’accurate sur Intel,
les entrées invalides, et le processus tué/récupéré avec verrou libéré après
expiration ou `KeyboardInterrupt`. Les tests réels sont signalés comme ignorés si les poids
n’ont pas été préparés ; lorsqu’ils existent, un parseur indisponible est un
échec, pas un succès silencieux.
