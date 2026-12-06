# Couverture fonctionnelle

Cette liste décrit le code développé, pas une certification de qualité ni une
preuve d’exécution de l’interface sur macOS. L’objectif est ambitieux ; ne pas
présenter ce projet comme un remplacement déjà équivalent à Antidote.

| Usage | État et méthode | Limite connue |
| --- | --- | --- |
| Correction orthographique et grammaticale | Moteur Grammalecte 2.3.0 réellement embarqué | Couverture propre à Grammalecte, pas au moteur Antidote |
| Explications et suggestions dans le texte | Éditeur NSTextView, plages UTF-16, liste à deux colonnes et bulle native | Recette native macOS encore nécessaire |
| Graphie traditionnelle/1990 | Dictionnaires Grammalecte sélectionnables | Ne couvre pas tous les réglages régionaux d’Antidote |
| Typographie et formatage en lot | Détections du moteur et application des suggestions de typographie | Seules les corrections non chevauchantes sont appliquées |
| Style et répétitions | Règles locales explicables, mots fréquents, phrases longues | Pas d’évaluation sémantique exhaustive du ton ou du raisonnement |
| Tournures et révision | Filtres pour passifs possibles, négations combinées, locutions nominales et introductions impersonnelles | Repérages prudents de surface, passif appuyé sur la morphologie ; aucune conversion automatique du sens |
| Statistiques | Comptages, longueur des phrases, temps de lecture et lisibilité estimée | Syllabation heuristique ; le score n’est pas une note de qualité |
| Inspection rapide | Catégories de mots via NSLinguisticTagger | Étiquetage local macOS, distinct de l’analyse entraînée |
| Structure syntaxique | Arbres de dépendances, sujets, objets, compléments, subordonnées, lemmes et morphologie ; spaCy 3.8.7, CamemBERT ou md au choix | Analyse probabiliste, 12 000 unités UTF-16, 4 000 tokens ; certains rattachements restent erronés ; accurate indisponible sur Intel |
| Sens, logique et pragmatique | Relecture par le modèle local 8B : ambiguïté, logique, ton, référence, certitude et cohérence ; preuves textuelles et questions de relecture | Hypothèses à vérifier humainement ; citations contrôlées, interprétation non certifiée ; aucune vérification de faits externes |
| Définitions et exemples | Wiktionnaire francophone importé intégralement pour la langue française | Corpus communautaire hétérogène ; formes fléchies et lemmes comptés séparément |
| Synonymes et antonymes | Relations explicitement présentes dans les articles | Couverture très inégale ; pas de synonymes inventés |
| Origines, prononciations, formes | Champs du corpus conservés et présentés | Certains articles n’en contiennent pas |
| Mots liés | Relations lexicales du corpus | Pas un dictionnaire éditorial de familles morphosémantiques |
| Famille | Rubrique dédiée aux dérivés et apparentés explicitement déclarés, avec type de relation et article sélectionné | Un apparenté lexical n’est pas une preuve de famille morphologique ; données inégales |
| Citations | Rubrique dédiée aux exemples ayant une référence réelle, texte et attribution conservés | Pas de chronologie éditoriale ; le lien mène à l’article qui transmet la citation |
| Cooccurrences | Index local réellement produit de 721 031 exemples, comptes et concordances consultables | Au plus 1 000 exemples correspondants par requête, tous homographes confondus ; pas de relations syntaxiques ni de fréquence générale du français |
| Conjugaison | Conjugueur Grammalecte et repli corpus | Verbes défectifs conservés comme tels ; pas de formes inventées |
| Recherche rapide | Huit modes : préfixe, exact, contient, suffixe, motif, anagrammes, anagrammes à jokers et rimes phonétiques | Deux jokers latins maximum pour les anagrammes ; motifs trop larges refusés |
| Recherche avancée | 30 capacités et filtres combinables : définitions FTS, homophones, phonèmes, lemmes, proximité, lettres, catégories, syllabes, registres, domaines, fréquence, etc. | Couverture propre aux sources ; au plus 200 résultats et 2 secondes ; le détail des 30 critères figure dans EXPLORER.md |
| Histoire et sens | Étymologies, citations référencées et mentions de dates de la notice sélectionnée, sens et registres conservés | Mentions de dates incertaines, pas de premières attestations certifiées ni de courbe historique des sens |
| Fréquences | 142 694 lignes Lexique 3.83 ; livres et sous-titres séparés, formes et lemmes, occurrences par million | Pas une fréquence universelle ni une désambiguïsation des sens ; 153 951 notices correspondent aux formes/catégories Lexique |
| Guides | 78 articles originaux, consultation et recherche locales, dont 20 nouveaux sur la syntaxe, les corpus et la relecture | Couverture éditoriale propre à Sillage ; pas les articles propriétaires d’Antidote |
| Favoris et dictionnaire personnel | Stockage local et règles ignorées | Aucune synchronisation cloud |
| Règles personnalisées | Expressions littérales, explication, suggestion, activation | Pas d’éditeur de règles grammaticales contextuelles |
| Historique des textes | Documents JSON atomiques et récupération après corruption | Les données restent sur le disque utilisateur |
| Import/export | Texte, Markdown, RTF, HTML et DOCX en entrée ; TXT/Markdown/RTF/HTML/DOCX en sortie ; exports atomiques | Notes, médias, pagination Word et tableaux éditables non reproduits ; import borné et limites signalées |
| Texte enrichi | Styles persistés en JSON et sauvegardes, édition/copie/collage natifs, gras, italique, soulignement, barré, police, couleur, alignement, titres et listes simples | Sous-ensemble documenté des formats ; conversions de polices et arrondis DOCX possibles ; annotations de correction temporaires |
| Impression et lecture vocale | Services locaux AppKit | La voix dépend des voix déjà installées sur le Mac |
| Reformulation locale | Ministral 3 8B Instruct Q5 fourni et vérifié, llama.cpp Metal, contexte limité pour M1 16 Go | Inférence 8B et fidélité linguistique encore à valider sur le Mac cible |
| Intentions de reformulation | Réécrire, Retoucher, Raccourcir, Soutenir, Modérer et Épicéniser, mêmes consignes locales et API | Les contraintes de conservation du sens sont des instructions au modèle, pas des garanties vérifiées automatiquement |
| Comparaison des reformulations | Passages annotés, liste avant/après et proposition contextuelle ; application par passage ou globale | Une application partielle invalide les autres plages ; comparaison bornée et regroupement des changements étendus |
| Reformulation via API | Fournisseur compatible OpenAI, modèle et URL configurables, clé dans le Trousseau | Connexion et compte fournisseur éventuellement nécessaires ; texte envoyé seulement à la demande |
| Analyse d’un dossier | Analyse de fichiers UTF-8 .txt, .md, .tex avec rapport JSON | Premier niveau uniquement, balisage compris ; pas de modification automatique des originaux |
| Intégrations et surveillance des courriels | Hors périmètre demandé | Copier-coller manuel |
| Anglais | Hors périmètre de cette première version | Moteur et corpus français |

L’organisation visuelle reprend les conventions d’une suite linguistique de
bureau : espace de correction, espace dictionnaires, espace guides, liste compacte de détections et correction contextuelle.
Les dictionnaires et guides ont leur propre navigation latérale bleue. Il ne s’agit pas d’une reproduction pixel par pixel des
écrans ni des marques d’Antidote.

Les nouvelles méthodes et leurs bornes sont détaillées dans [USAGES.md](../../../docs/USAGES.md),
[SEARCH.md](../../../docs/SEARCH.md), [DOCUMENTS.md](DOCUMENTS.md),
[RICH-DOCUMENTS.md](RICH-DOCUMENTS.md), [EXPLORER.md](../../../docs/EXPLORER.md),
[SYNTAX.md](../../../docs/SYNTAX.md), [DEEP-ANALYSIS.md](../../../docs/DEEP-ANALYSIS.md),
[REWRITE-MODES.md](../../../docs/REWRITE-MODES.md) et [REVISION.md](../../../docs/REVISION.md).
