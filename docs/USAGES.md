# Usages attestés et détails lexicaux locaux

`engine/sillage/lexical_details.py` exploite les notices Wiktionnaire brutes
conservées dans `entries.payload` (JSON compressé zlib), sans téléchargement,
modèle génératif ni dépendance Python externe.

Intégration par le parent, avec l’instance `Lexicon` déjà ouverte :

```python
from sillage.lexical_details import lexical_details
result = lexical_details(lexicon, word, entry_id=entry_id, limit=60)
```

Le paramètre JSONL `entryID`, si présent, doit être transmis comme `entry_id`.
Les champs retournés sont `word`, `families`, `citations`, `cooccurrences`,
`source`, `license`, `scope` et `message`. Afficher `scope` et `message` avec les
comptages : leur périmètre est indispensable à leur interprétation. Le parent
possède le dispatch JSONL, les types Swift et leur présentation.

## Relations et citations

Les relations viennent exclusivement des champs `derived` et `related`, à la
racine et dans les sens de la notice. Chaque résultat précise « Dérivé déclaré »
ou « Apparenté déclaré (relation lexicale) ». `related` n’est pas une preuve de
famille morphologique. Aucun rapprochement n’est déduit d’un préfixe commun,
d’une ressemblance, d’un synonyme ou d’une définition.

Les citations sont des exemples possédant réellement un champ `ref` non vide.
Le texte et la référence sont conservés ; aucun auteur, ouvrage ou millésime
n’est ajouté. `sourceURL` renvoie à l’article du Wiktionnaire qui transmet cet
exemple ; ce n’est pas une assertion de lien direct vers l’ouvrage cité.
`entryWord` indique l’article d’origine. Les exemples sans référence peuvent
contribuer aux concordances, mais ne sont jamais promus en citations sourcées.
La licence du corpus est CC BY-SA 4.0, avec attribution aux contributeurs du
Wiktionnaire et à l’extraction Kaikki / Wiktextract.

Avec `entry_id`, familles et citations proviennent uniquement de cette notice,
y compris lorsqu’un autre homographe porte le même mot. Les requêtes sur les
entrées, alias et liens explicites `form_of`/`alt_of` sont bornées ; au plus
64 notices distinctes sont retenues. Un identifiant absent de cette sélection
produit un résultat vide et un message explicite. Sans identifiant, les notices
du mot et ses lemmes explicitement reliés peuvent être réunis.

## Index reproductible

```bash
python3 tools/prepare-usage-index.py
# Autres chemins : --input /chemin/lexicon.sqlite3 --output /chemin/usage.sqlite3
```

L’outil lit séquentiellement les notices brutes du lexique existant. Il écrit
une base temporaire propre au processus, contrôle SQLite, synchronise puis
publie par remplacement atomique. Une erreur de lecture ou d’intégrité ne
remplace pas l’index précédent. L’index n’effectue aucun téléchargement et
n’altère pas le lexique. Le rapport JSON est publié séparément après la base ;
le moteur valide les métadonnées de la base, sans dépendre de ce rapport.
Une reconstruction avec les mêmes entrées et la même version de SQLite produit
les mêmes octets (vérifié sur fixture).

`resources/usage-report.json` conserve les comptages exacts, l’empreinte SHA-256
de la base produite, les limites, la méthode et la provenance complète du
lexique source. La base contient ces métadonnées sauf sa propre empreinte et sa
taille finale. Le moteur exige une version compatible, `complete=true` et une
empreinte du lexique concordante : version du schéma, métadonnées de source
(dont SHA-256 de l’archive), comptages du lexique et taille du fichier. Les dates
et chemins du fichier sont exclus pour permettre sa copie dans le bundle.
Cette vérification locale ne recalcule pas le hash des plusieurs Gio du lexique
à chaque consultation ; elle ne constitue pas une vérification cryptographique
de chaque notice à l’exécution.

La base `usage.sqlite3` reste un artefact local non committé. Le script de
construction l’inclut à côté de `lexicon.sqlite3` depuis les ressources préparées.
Sans cet artefact, ou si
sa provenance/version ne concorde pas, le repli local reste disponible.

## Comptages et bornes

L’unité indexée est un **exemple/article**, issu de `examples` à la racine ou
dans les sens. Un exemple peut contenir plusieurs phrases : aucune segmentation
artificielle en phrases n’est appliquée. Les doublons de texte dans une même
notice sont éliminés ; les doublons entre notices sont conservés et peuvent
donc augmenter le compte. Les références différentes d’un même texte restent
consultables comme citations distinctes.

La tokenisation reconnaît les suites de lettres Unicode après NFC, puis utilise
la normalisation du lexique : casse et accents neutralisés, ligatures harmonisées.
Apostrophes et tirets séparent les tokens. Il n’y a ni lemmatisation, ni extension
aux formes fléchies de l’ancre, ni analyse syntaxique. Un compte est le nombre
d’exemples examinés contenant les deux tokens, une seule fois par exemple,
quelles que soient les répétitions du token dans celui-ci. Les suggestions sont
classées par compte décroissant puis ordre alphabétique. La liste explicite de
mots-outils exclus des suggestions se trouve dans `STOP` ; ces tokens peuvent
toujours servir d’ancre.

Les requêtes de concordance utilisent la clé primaire `(token, sentence_id)`
puis la clé entière des exemples, en lecture seule. Au plus **1 000 premiers
exemples correspondants dans l’ordre du corpus** sont examinés. Il ne s’agit
pas d’un échantillon aléatoire : cette borne peut favoriser certains articles.
Les comptes sont exacts dans cette sélection, pas nécessairement dans tout
l’index, et ne représentent jamais des fréquences générales du français.
Même avec `entry_id`, les concordances indexées couvrent tous les articles et
homographes : `scope` l’annonce explicitement. Sans index, seuls les exemples
des notices sélectionnées sont examinés, avec la même borne.

Autres limites :

- Mot et identifiant : 256 caractères ; chaînes Unicode invalides rejetées.
- 60 éléments maximum par rubrique ; deux exemples maximum par cooccurrence.
- Textes et références : 2 000 caractères maximum ; les plus longs sont omis,
  jamais présentés comme des citations intégrales tronquées.
- Index : exemples contenant au plus 128 tokens distincts, tokens de 2 à
  64 lettres ; exemples vides ou sans token omis et comptés dans le rapport.
- Notice brute : 4 Mio compressés et 4 Mio décompressés maximum. Une notice
  invalide interrompt la construction ; à la consultation elle est omise et
  signalée. Le chargement des notices reste limité à 64 résultats au total,
  avec une lecture SQL bornée de chaque payload. Mémoire de travail du constructeur : une notice et cache SQLite
  de 32 Mio, avec tri temporaire sur disque.
- Ancre des cooccurrences : un token simple seulement ; les expressions
  restent consultables pour leurs relations et citations avec message explicite.
- Une limite d’instructions SQLite protège les lectures d’un index malformé ;
  une erreur provoque le repli, sans parcours du corpus principal. Les textes
  indexés dépassant les bornes sont refusés avant toute concordance ; la lecture
  SQL des textes et des métadonnées est elle-même bornée.

Vérification ciblée :

```bash
python3 -m unittest discover -s engine/tests -p test_lexical_details.py -v
```

## Construction sur le corpus conservé

La construction réelle a parcouru **2 112 393 notices** et retenu **721 031
exemples/article**, issus de **333 249 notices**, pour **16 481 591 associations
token–exemple**. Parmi les exemples dédoublonnés retenus, **613 355** ont un
champ de référence dans leur première occurrence. Ont été exclus : **9**
occurrences trop longues, **143** exemples dépassant 128 tokens distincts et
**42** exemples sans token admissible. Les exclusions de longueur sont comptées
avant dédoublonnage ; les autres exclusions le sont après dédoublonnage par
notice.

La base produite occupe **438 042 624 octets** (environ 417,75 Mio), avec le
SHA-256 `abdcb7ca98780b2d24d65302c1ce5996b9b65a1a8ce7b6af1a234e6186a9a375`.
Le rapport complet est `resources/usage-report.json`. La préparation a pris
233 secondes dans cet environnement Linux ; ce n’est pas une mesure sur M1.
Les consultations réelles de « amour », « chat », « café » et « le » ont utilisé
1 000 exemples chacune, avec recherche sur la clé primaire des associations
puis celle des exemples (plan SQLite vérifié). Leur durée observée était de
120 à 205 ms ici, sans garantie de performance sur le Mac cible.
