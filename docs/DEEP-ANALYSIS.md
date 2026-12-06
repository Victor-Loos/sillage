# Inspection de la structure et du sens

Dans le correcteur, ouvrir **Inspection**, puis **Analyser la structure
syntaxique…** ou **Relire le sens et la cohérence…**. Une fenêtre native présente
le texte source à gauche et le résultat à droite. L’utilisateur peut sélectionner
un passage et activer « Sélection uniquement ». Chaque lancement est explicite.
Les liens vers les 20 nouveaux guides sont accessibles dans cette fenêtre.

## Structure entraînée

**Précision** charge le modèle français CamemBERT via spaCy, **Équilibré** le
modèle md. Les mots exposent lemme, nature, morphologie et fonction ; les
dépendances rendent consultables les rattachements des compléments et des
propositions. Un clic sélectionne la plage source lorsqu’elle est alignée.
Les libellés sont français ; les codes Universal Dependencies restent conservés.
L’analyse peut se tromper, notamment sur une phrase ambiguë ou un genre de texte
éloigné des corpus d’apprentissage. Elle ne constitue pas une décision normative.

Les limites et licences détaillées sont dans [SYNTAX.md](SYNTAX.md). Les deux
modèles restent distincts : un profil absent produit un état indisponible,
sans substitution. Sur M1 le profil précis est préparé par défaut ; sur Intel,
seul le profil équilibré fait partie du verrouillage de dépendances retenu.
Le worker syntaxique se termine après sa réponse et libère ses poids.

## Relecture du sens

Cette fonction utilise **uniquement le modèle GGUF local** configuré pour la
reformulation. La sélection d’un fournisseur API pour reformuler ne modifie pas
cette destination. Aucun texte n’est envoyé à une API par cette fonction.
Le runtime llama.cpp est lancé sur loopback, puis arrêté dans tous les chemins
de terminaison ; l’application ne télécharge ni modèle ni runtime.
Le runtime choisi est transmis à chaque demande locale, y compris après un
changement de réglage sans relancer l’application. Reformulation et revue du
sens partagent une file générative ; la syntaxe dispose d’une file séparée,
distincte de celle de la correction et des dictionnaires.

Six types de pistes sont proposés : ambiguïté, logique, ton, référence,
degré de certitude et cohérence. Chaque carte contient une citation principale,
d’éventuels autres passages, une explication et une question de relecture.
Les observations restent des **hypothèses**. Un désaccord, une nuance ou une
construction grammaticale correcte ne doivent pas devenir des fautes par principe.
Le modèle ne vérifie pas les faits externes et ne modifie aucun texte.

Le moteur demande un JSON contraint par schéma, au plus 12 observations.
Il calcule lui-même les positions depuis les citations : celles-ci doivent être
uniques, réellement présentes et intégralement équivalentes après NFC.
Une citation inventée, ambiguë ou ne couvrant qu’une partie d’un groupe d’accents
est écartée. Le résultat le signale s’il a rejeté des observations.
Swift vérifie à nouveau ces preuves, les limites UTF-16 et les identifiants.
Cela atteste la présence des passages, **pas la justesse de leur interprétation**.

Les bornes sont 12 000 caractères Unicode côté moteur et, par prudence, 12 000
unités UTF-16 dans la fenêtre native ; génération locale limitée par le profil
M1 (300 secondes par défaut, délai client 360 secondes).
Une sortie tronquée ou invalide devient une erreur exploitable, jamais un
rapport prétendument complet. Les erreurs ne contiennent ni clé ni texte soumis.

## Fraîcheur, annulation et export

Le résultat appartient au document et à la version exacte envoyée, comparée en
UTF-16. Modification du texte, changement de document, de sélection analysée,
de profil ou de runtime invalident la proposition ; les réponses tardives sont
ignorées. Fermer la fenêtre annule les tâches. Les surbrillances utilisent des
attributs temporaires AppKit et ne rejoignent ni sauvegarde ni export documentaire.

L’export JSON du rapport passe par un panneau natif. Sa fraîcheur est revérifiée
après fermeture du panneau : un ancien rapport n’est pas écrit sous l’identité
d’un texte modifié entre-temps. Cet export contient le texte cité et doit être
traité comme les autres documents personnels.

## Recette de qualité

```sh
python3 tools/evaluate-deep-analysis.py
python3 tools/evaluate-deep-analysis.py --skip-syntax --with-meaning
```

L’outil n’effectue aucun téléchargement. Les quatre cas syntaxiques vérifient
quelques relations attendues et l’identité des plages ; les quatre textes de
sens demandent une appréciation humaine. `--case IDENTIFIANT` sélectionne un cas,
`--runtime` et `--model` choisissent des fichiers locaux. `--context-size` permet
un contexte réduit pour un hôte d’essai, enregistré dans le rapport sans modifier
le profil livré. Aucun score global de qualité n’est déduit de ces exemples.
Le code de sortie vaut 1 en cas d’échec technique ou de contrôle automatique,
2 pour une sélection de cas invalide. Un code 0 valide seulement ces contrôles,
jamais la pertinence linguistique des hypothèses ; `humanAssessment` reste vide.

Les inférences réelles et tests automatisés du moteur sont réalisés sous Linux.
Il reste à vérifier sur le M1 la mémoire, la latence, les clics et l’annulation,
et à compiler les types SwiftUI/AppKit avec le SDK Apple.
