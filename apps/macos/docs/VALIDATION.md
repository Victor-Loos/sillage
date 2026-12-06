> Relevé historique du client natif. Les chemins source sont désormais dans
> `apps/macos` et `engine` ; la migration du dépôt ne constitue pas une nouvelle
> validation de l’interface sur Mac.

# Vérifications et recette macOS

## Environnement de développement

Développement effectué sous Ubuntu 24.04 / WSL2, Python 3.12 et Swift 6.0.3.
SwiftUI et AppKit ne sont pas disponibles sous Linux. Les tests du cœur Swift,
le moteur Python et la base lexicale sont exécutables ici ; l’interface macOS
doit encore être compilée et essayée sur un Mac. Aucun `.app` macOS exécutable
n’a été produit dans cet environnement.

## Vérifications automatisées

Dernière vérification locale : **23 octobre 2026**, sur l’état livré.

- **135 tests Swift réussis**, incluant le client API avec serveur HTTP loopback,
  les échanges DOCX enrichis JSONL, l’exploration, la structure syntaxique,
  les preuves de relecture et les sauvegardes de styles.
- **239 tests Python exécutés : 238 réussis, 1 ignoré**, avec les trois corpus
  et les deux modèles syntaxiques réels préparés. Le test ignoré est l’inférence llama.cpp optionnelle,
  faute de runtime et de petit modèle de test configurés dans cette exécution.
- Cœur compilé en mode Swift 6 strict ; syntaxe de l’interface vérifiée pour
  `arm64-apple-macos14.0` et `x86_64-apple-macos14.0`.
- SHA-256 des poids GGUF et des fichiers Grammalecte vérifiés ; archives CPython
  macOS arm64 et x86_64 téléchargées et contrôlées.
- Revue de l’intégration : 24 contrôles temporaires de routage et de chemins,
  ainsi que 14 scénarios d’assemblage simulés. Ils vérifient notamment le refus
  d’un bundle avec poids sans runtime Metal, la détection après déplacement de
  l’app et le rejet des reformulations périmées. Ces simulations sous Linux ne
  remplacent pas un assemblage réel sur Mac.
- Nouveaux usages : index de **721 031 exemples**, intégrité SQLite, SHA-256 et
  provenance vérifiés. Un parcours JSONL réel de huit requêtes couvre les nouvelles
  recherches, les usages, un DOCX Unicode, les quatre repères stylistiques et la
  reprise après un fichier absent. Les mesures Linux ne préjugent pas des latences M1.
- Intégration approfondie : neuf requêtes JSONL réelles couvrent l’exploration,
  l’histoire/fréquence de l’adjectif « fort », les deux modèles syntaxiques,
  un DOCX enrichi Unicode et la reprise après un profil invalide. Cinq réponses
  réelles sont ensuite décodées et validées par les modèles Swift publics.
- Assemblage et préparation : huit tests simulés vérifient profils par architecture,
  ressources, signature demandée, contrôles d’échec et conservation de l’app
  précédente, y compris un échec au déplacement final. Le script refuse un autre
  modèle syntaxique que celui attendu et toute erreur de découverte/inspection
  des binaires. Les défaillances de préparation Metal conservent aussi le runtime
  précédent. Une contre-revue a contrôlé la restauration après SIGTERM entre
  les déplacements de publication.

Les tests couvrent les points suivants :

- Correction grammaticale et orthographique réelle par Grammalecte 2.3.0 ;
  contrôle de la version et de l’intégrité des fichiers embarqués.
- Dictionnaires orthographiques traditionnels et rectifiés, options isolées
  entre requêtes, mots et règles ignorés.
- Positions UTF-16, emoji, accents composés/décomposés, retours de ligne et
  application de corrections multiples ; détection des plages invalides.
- Paradigmes de conjugaison réguliers, irréguliers, pronominaux et défectifs.
- Import JSONL streaming, recherches littérales et normalisation Unicode,
  rimes phonétiques, formes fléchies, sources et licences conservées.
- Motifs et anagrammes à jokers : caractères littéraux, multiensembles de lettres,
  délai SQL commun, interruption explicite et reprise de la connexion.
- Usages attestés : références réelles, sélection d’homographe, périmètres des
  comptes, index absent/incompatible et notices ou contenus d’index invalides.
- DOCX : paragraphes, tableaux, suppressions suivies et marques de paragraphe,
  archives et XML bornés, propriétés de formatage sans tabulations parasites.
  Exports : Unicode, métacaractères et conservation des premiers sauts de ligne HTML.
- Révision : vrais participes Grammalecte, contre-exemples adjectivaux/actifs,
  négations et locutions précises, options et règles ignorées, guides associés.
- Protocole JSONL réel entre Swift et Python, requêtes concurrentes sérialisées,
  erreurs, réponse tronquée, délais, annulation et gros volumes stderr.
- Sauvegardes atomiques, restauration de la révision précédente et conservation
  des fichiers corrompus en quarantaine.
- Reformulation : cycle de vie réel de sous-processus et serveur HTTP local de
  test, erreurs de modèle, délais de chargement et de génération, arrêt SIGTERM
  du worker et récupération du runtime. Ces fixtures ne simulent pas la qualité
  d’un modèle de langue.
- Une inférence réelle llama.cpp avec Qwen 2.5 0,5B Q4 a également été exécutée
  sous Linux. Le petit modèle utilisé pour cette vérification technique n’est
  pas retenu comme moteur de production : il peut altérer le sens.
- Compilation du cœur en mode Swift 6 strict et analyse syntaxique de la branche
  macOS avec une cible Apple Silicon. Cette dernière ne vérifie pas les types
  SwiftUI/AppKit.
- Téléchargement et SHA-256 des runtimes CPython macOS Apple Silicon et Intel
  vérifiés. Leur exécution exige macOS et reste à confirmer sur un Mac.
- Poids officiels Ministral 3 8B Q5_K_M téléchargés et vérifiés : taille, GGUF et
  SHA-256. Le profil M1 16 Go est configuré ; aucune inférence 8B complète n’a
  réussi ici, et aucune mesure de mémoire/performance Metal n’est réalisée sous Linux.
- Client API : vrais échanges HTTP avec un serveur local de test, paramètres
  modernes et historiques, annulation, erreurs expurgées et redirections
  refusées. Aucun appel à un fournisseur commercial ni clé réelle utilisés.

Commandes : `tools/verify.sh`, puis, sur un Mac, `tools/prepare-llama.sh` et
`apps/macos/tools/build-macos.sh`. Les tests d’inférence technique supplémentaires utilisent
`SILLAGE_TEST_LLAMA_SERVER` et `SILLAGE_TEST_MODEL_PATH` pour désigner un runtime
et un petit modèle déjà présents ; ils sont ignorés si ces fixtures sont absentes.
La CI `.github/workflows/verify.yml` prévoit un runner macOS pour compiler
l’interface, mais n’a pas été déclenchée depuis cet environnement local.

## Inspection, exploration et documents enrichis

Les deux vrais modèles français sont préparés et exécutés sous Linux : md et
CamemBERT. Les tests vérifient les dépendances, les compléments et subordonnées,
les contractions, les accents décomposés et les positions UTF-16. Les profils
restent isolés : ressources absentes, profil invalide, timeout et annulation
ne produisent jamais un résultat d’un autre modèle. Les roues et modèles sont
épinglés ; les paquets natifs macOS sont préparés et inspectés, sans exécution
sur Mac. Les mesures CPU ponctuelles figurent dans [SYNTAX.md](../../../docs/SYNTAX.md).

La relecture du sens est testée avec un vrai sous-processus HTTP local de
recette : schéma de génération, citations uniques, preuves secondaires,
rejet des sorties inventées/ambiguës et des normalisations partielles. Swift
revérifie les preuves et la version du document. Ces tests ne mesurent pas la
pertinence des interprétations d’un modèle. Une tentative réelle avec le Q5 8B
sur l’hôte Linux a atteint 300 secondes sans rapport ; aucune qualité de revue
8B ni performance M1 n’est donc déclarée validée. Voir [MODEL-M1.md](MODEL-M1.md).

Le corpus explorateur contient 2 112 393 notices et 142 694 lignes Lexique.
Son intégrité et sa provenance sont vérifiées ; les tests couvrent les filtres
combinés sur une même notice/ligne, les homographes, dates incertaines, unités
de fréquences, requêtes bornées et récupération après erreur. Les 30 capacités
ne sont pas un décompte artificiel des minima et maxima d’un même intervalle.

Les tests de documents enrichis couvrent l’export DOCX réel et déterministe,
l’héritage et la désactivation de styles, les corrections sans contamination
des styles voisins, la suppression d’un paragraphe, les sauvegardes de styles
sans édition du texte et le trajet réel Swift/JSONL/export/import. Les lectures
locales bornées rejettent les FIFO ; les exports trop grands sont refusés avant
de lancer le moteur. Les commandes AppKit, le presse-papiers et l’IME restent
à tester nativement. Les propriétés du dernier paragraphe vide sont désormais
capturées et restaurées séparément dans l’éditeur ; la persistance JSON et les
mutations sont vérifiées en Swift portable. Le raccordement AppKit et les
limites des échanges RTF/HTML figurent dans [RICH-DOCUMENTS.md](RICH-DOCUMENTS.md).

L’audit complet et ses corrections sont décrits dans
[AUDIT-2026-10-23.md](AUDIT-2026-10-23.md). Les nouveaux tests couvrent notamment
les identités NFC/NFD des snapshots/configurations API, les plages syntaxiques
exactes, les couleurs invalides, les lectures FIFO, le résultat JSONL trop grand,
les variantes DOCX, les archives sources préservées et les codes d’échec des
outils d’évaluation. Les cas AppKit supplémentaires sont conditionnels macOS et
ne sont pas compris dans le nombre de tests exécutés sous Linux.

L'audit des performances et les comparaisons avant/après figurent dans
[PERFORMANCE.md](PERFORMANCE.md). Les tests supplémentaires couvrent les
styles UTF-16 et corrections groupées, la rétention morphologique, l'annulation
des calculs et écritures et l'arrêt du processus précédent avant redémarrage.
Les gains Linux ne valident pas la réactivité native sur M1.

La revue d’architecture complémentaire vérifie quatre processus de contrôle
distincts, la disponibilité des files interactive et de dossier pendant les
analyses longues et l’arrêt de tous les clients. Les choix successifs de runtime
sont vérifiés sur un même serveur et dans les paramètres JSONL Swift, y compris
la revue du sens, les chemins invalides et le retour au réglage par défaut.
Les nouvelles sorties incomplètes, refusées ou avec appels d’outils sont rejetées
avec récupération du processus. Deux serveurs HTTP locaux confirment aussi
qu’une redirection de `/health` ou de génération ne contacte jamais sa destination.
Ces tests ont reproduit les défauts correspondants avant les corrections.

Recette reproductible : `tools/evaluate-deep-analysis.py`. Aucun téléchargement
ou appel API n’a lieu. Les sorties JSON de recette sont ignorées par Git.

## Refonte à partir des captures de référence (vérifications précédentes)

Le correcteur utilise désormais une barre compacte, une liste à deux colonnes et
un `NSPopover` ancré au mot. Une revue indépendante a vérifié 27 cas ciblés du
modèle, notamment la navigation entre filtres et le refus d’anciennes plages.
La revue des ouvrages a passé 36 assertions ciblées et corrigé la conservation
du guide sélectionné ainsi que le compteur de conjugaison sans notice lexicale.
Le pont AppKit a également passé 1 221 contrôles Unicode sur ses fonctions de
plages et de remplacement. La comparaison des reformulations a passé 8 355 cas
Unicode et 50 assertions d’acceptation ; neuf tests de non-régression sont
conservés dans `apps/macos/Tests/SillageAppTests/RewriteComparisonTests.swift`. Le helper
pur Swift se compile en mode Swift 6 strict sous Linux. Ces harnais Linux portent sur de la logique extraite,
pas sur la distribution d’événements d’une application macOS. Les nouvelles
exécutions Python sans le petit modèle configuré comptent un test ignoré ;
l’exécution complète avec ce modèle figurait déjà dans la validation du moteur.

La maquette interactive a été contrôlée à 1 000, 728 et 360 pixels : correction
d’un exemple, fermeture avec Échap, navigation des quatre espaces et absence de
débordement horizontal. Les textes lexicaux montrés viennent du corpus préparé ;
les guides viennent des ressources du projet. La reformulation de la maquette
est un exemple préparé et ne contacte aucun modèle. L’application native, elle,
compare uniquement une réponse réellement obtenue du fournisseur choisi.

## Recette manuelle à effectuer sur Mac

1. Compiler et ouvrir `dist/Sillage.app` ; vérifier le statut grammatical et le
   nombre d’entrées locales. Essayer une copie sur un Mac sans Python installé.
2. Couper la connexion Internet, puis corriger « Les chat dorment. Elle a manger
   une pomme. » et rechercher « sillage », « écrire », « cœur » et « chevaux ».
3. Appliquer une suggestion après un emoji, vérifier la bonne portion modifiée,
   annuler puis rétablir ; saisir des accents avec les méthodes d’entrée macOS.
4. Parcourir les détections au clavier, cliquer un passage souligné, changer de
   filtre et consulter un guide contextuel. Fermer la bulle avec Échap ; la
   rouvrir au clic, modifier le texte et changer de document pendant son affichage.
   Vérifier qu’elle se ferme et ne revient pas sur une simple actualisation.
5. Tester des textes français sans fautes, littéraires et techniques pour mesurer
   les faux positifs, puis des erreurs authentiques pour mesurer les omissions.
   Ne pas confondre une grande base de données avec une qualité éditoriale égale.
6. Vérifier les dictionnaires : synonymes, antonymes, étymologie, conjugaison,
   rimes, huit modes de recherche, familles, citations et cooccurrences. Changer
   rapidement d’homographe et vérifier que les rubriques suivent sa sélection.
   Contrôler les sources, périmètres, favoris et renvois. Les champs absents doivent
   rester absents et ne pas produire de contenu inventé.
7. Ajouter un mot personnel et une règle personnalisée, relancer l’application
   et confirmer leur persistance et leur effet sur la correction.
8. Importer texte, Markdown, RTF, HTML et DOCX ; lancer un autre import, modifier
   le texte ou fermer la fenêtre pendant l’extraction. Exporter dans les cinq
   formats, rouvrir les résultats et tester les sauts de ligne et accents/emoji.
   Imprimer et vérifier qu’aucun fichier d’origine n’a été écrasé.
9. Réviser un dossier, arrêter puis relancer l’analyse ; contrôler le rapport
   JSON, la limite des textes et le maintien de la réactivité de l’éditeur.
10. Taper puis quitter immédiatement ; relancer et vérifier la dernière version.
    Supprimer un document dans l’historique et vérifier qu’il ne réapparaît pas.
11. Avec un modèle GGUF adapté à la RAM, vérifier les six intentions de
    reformulation, le respect du sens, l’absence de texte tronqué et la réaction
    à un modèle incompatible. Quitter pendant une génération et vérifier
    qu’aucun processus llama-server ne subsiste. Examiner les changements dans
    le texte, appliquer un seul passage puis confirmer que les autres plages
    sont invalidées ; tester insertions, suppressions et accents décomposés.
12. Vérifier mode sombre, VoiceOver, navigation clavier, taille de texte, fenêtre
    minimale, puis les deux architectures si les deux distributions sont visées. Essayer
    aussi la fenêtre minimale à 850 pt, les trois volets des ouvrages et le
    défilement des articles.
13. Configurer une API de test dans Réglages > API, enregistrer puis supprimer la
    clé du Trousseau, sélectionner explicitement ce fournisseur et vérifier la
    destination affichée. Confirmer qu’aucun texte n’est envoyé en saisissant,
    corrigeant ou consultant les dictionnaires, ni en mode local. Tester ensuite
    une requête explicite et son annulation. Une panne API ne doit jamais
    déclencher une demande à un autre serveur.
14. Dans Inspection, analyser sujets, objets, relatives et complétives avec les
    deux profils. Cliquer les tokens, tester une sélection après un emoji et
    modifier la source pendant l’analyse. Vérifier annulation, absence de réseau,
    mémoire libérée et délai sur le M1. Pendant l’analyse, consulter les
    dictionnaires et vérifier que la correction reste disponible. Changer le
    runtime local, relancer une reformulation ou relecture et vérifier que le
    nouveau choix s’applique sans redémarrer l’application.
15. Relire les quatre cas de `evaluation/analyse-fr.json` avec le 8B. Évaluer les
    omissions, faux positifs et nuances ; vérifier les citations et le refus
    d’exporter un rapport devenu périmé après le panneau Enregistrer.
16. Combiner les critères avancés, examiner les unités livres/sous-titres et
    changer rapidement d’homographe dans Histoire. Une mention de date ne doit
    jamais être présentée comme première attestation certaine.
17. Appliquer des styles, corriger un mot, annuler et rétablir, coller du RTF et
    HTML, éditer avec une IME et relancer. Ouvrir l’export DOCX dans Word ou
    LibreOffice et vérifier titres, listes et paragraphes, sans attendre de
    reproduction de la pagination d’un autre logiciel.

La maquette HTML `interface-reference.html` sert à discuter la direction
visuelle. Elle ne sert pas de preuve d’exécution ou de conformité pixel par
pixel de l’interface native.
