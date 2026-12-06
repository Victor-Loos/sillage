# Direction de l’interface

La référence fournie par l’utilisateur est un correcteur Antidote à deux volets :
texte à gauche, liste compacte de mots détectés et de corrections à droite,
explication ouverte à proximité du mot. Cette structure guide l’interface native
SwiftUI/AppKit. Les marques, contenus et actifs graphiques restent propres au
projet.

## Palette et typographie

- Document : blanc #FFFFFF en mode clair, `textBackgroundColor` en mode sombre.
- Commandes : gris #F7F7F7, fourni par `windowBackgroundColor`.
- Séparateurs fins : #D8D8D8, adaptés par `separatorColor`.
- Texte : #222222, adapté par `labelColor`.
- Sélection et onglet actif : bleu #2682B2 ; pas de surfaces vertes décoratives.
- Erreurs : rouge #C83232 ; suggestions : vert #28763D. Ces couleurs expriment
  leur rôle linguistique, jamais un panneau ou une marque en arrière-plan.

SF Pro système pour les commandes (12 pt), le texte du correcteur (16 pt par
défaut), le statut (10–11 pt) et le titre du document (12 pt). Interligne du
correcteur 5 pt et espacement entre paragraphes 12 pt. Les articles lexicaux et
les guides utilisent la police système serif, 17 pt. Aucun slogan ni écran
promotionnel.

## Disposition

```text
[● ● ●  Sillage     Correction  Reformulation        Dictionnaires  Guides  ⋯]
[Langue  Typographie  Style    Révision⌄  Statistiques⌄  Inspection⌄     ⌕]
[ document.txt                                           ][ Langue       ]
[                                                        ][ Erreurs (14) ]
[ Le texte occupe la majeure partie de la fenêtre.         ][ faute   juste]
[               [suggestion · Corriger · Ignorer la règle] ][ …            ]
[               [explication et guide contextuel]         ][              ]
[ phrases · mots · caractères      ‹ ✓ × ›                ][ détections   ]
```

La barre principale mesure 42 pt, les filtres 30 pt et le bandeau de document
28 pt. Aucun rail latéral en correction. Le panneau de droite mesure environ
300 pt (redimensionnable), avec des lignes de 24 pt et des colonnes alignées
sur le mot source et la première suggestion. Pas de cartes ni de séparateur
entre chaque détection. L’élément sélectionné reçoit un fond gris discret et
un trait bleu à gauche.

Les explications et actions sont dans une bulle native ancrée au mot. La liste
reste ainsi consacrée au repérage et à la navigation. Les menus conservent les
réglages et outils secondaires. Les dictionnaires et guides disposent de leurs
propres listes de navigation ; ils ne cumulent pas deux rails latéraux.

## Vérification

La maquette HTML sert à comparer proportions, densité et interactions avec la
capture de référence. Elle ne remplace pas une capture de l’app native. Sous
Linux, l’analyse syntaxique Apple ne valide ni les types SwiftUI/AppKit, ni le
rendu, ni le comportement du popover ; ces points exigent une recette sur Mac.

## Dictionnaires, guides et reformulation

Les références fournies distinguent les familles d’écrans :

- **Correction** : pas de rail gauche. Texte sans empattements, barre de filtres
  compacte, liste de détections à droite et bulle au mot sélectionné.
- **Dictionnaires** : rail bleu ardoise #414F7C avec catégories, compteurs et
  aperçus ; articles blancs avec titres sans empattements, définitions serif,
  onglets d’articles et volet « Précisions ». Les informations absentes du corpus
  ne sont jamais remplacées par des barres ou statistiques inventées.
- **Guides** : rail bleu des catégories, liste d’articles étroite, puis article
  serif sur fond blanc. Le style typographique d’un ouvrage de langue s’applique
  au contenu, tandis que la navigation reste en police système.
- **Reformulation** : texte original annoté et liste des changements à droite,
  avec proposition contextuelle. Les segments proviennent d’une comparaison
  déterministe du texte soumis et de la réponse réellement obtenue du modèle.

## Icône de l’application

L’utilisateur a retenu le fleuron végétal ❧ de la première interface, en vert
#286347 sur un support clair #F2F3F1. Son croquis précise le tracé : la tige
descend en boucle allongée sous le croisement gauche, puis remonte vers le
feuillage. Le mouvement en S est celui de cette tige, avec le fleuron d’origine.
La branche est un contour plein à largeur variable : renflements doux,
extrémité modérément évasée avec une coupe oblique doucement concave évoquant l’attache
du pétiole à l’arbre, boucle asymétrique et épaississement vers le feuillage.
La dernière annotation accentue l’ondulation : sommet recourbé vers la droite,
boucle basse plus large et remontée courbe vers le feuillage.
La volute gauche est inclinée d’environ 9° dans le sens horaire, avec un raccord
court et progressif à la branche qui rejoint le feuillage. Le S est légèrement
rapproché de la feuille ; le coude intermédiaire indiqué dans la dernière
annotation est remplacé par une courbe plus basse et plus douce.
Il sert à l’icône macOS et à l’écran À propos. Aucun emblème n’est ajouté à la
barre supérieure. Le tracé vectoriel
`resources/Branding/fleuron.json` permet de reconstruire tous les formats sans
police installée ; provenance et licence sont fournies dans ce même dossier.
