# Recherche lexicale hors ligne

Les huit modes interrogent les graphies réellement indexées dans le corpus.
La recherche ignore la casse et les accents ; `œ` est normalisé en `oe`, `æ`
en `ae`. Une graphie absente ne produit pas de mot inventé.

| Mode | Exemple | Sens |
| --- | --- | --- |
| Commence par | `écol` | Graphies dont le début correspond |
| Mot exact | `cafe` | Graphie complète normalisée, comme `café` |
| Contient | `graph` | Sous-chaîne littérale, y compris la ponctuation |
| Finit par | `ologie` | Suffixe littéral ; `*` et `?` restent des caractères |
| Motif | `c?f*` | Mot entier : `?` vaut un caractère, `*` zéro ou plusieurs |
| Rimes | `amour` | Finale phonétique présente dans les données de prononciation |
| Anagrammes | `niche` | Même multiensemble de lettres, sans le mot saisi lui-même |
| Anagrammes à jokers | `ch?t` | `?` ajoute une lettre de a à z après normalisation |

Dans les motifs, les crochets sont littéraux, pas des classes de caractères.
Les anagrammes ignorent espaces, chiffres, apostrophes et ponctuation ; elles
peuvent donc inclure une expression ou un sigle. Chaque ligature contribue ses
lettres normalisées. Les anagrammes à jokers acceptent deux `?` au maximum et
48 lettres normalisées ; `*` n’y est pas autorisé. Les substitutions sont
énumérées dans l’index des signatures, sans modèle génératif.

L’application affiche au plus 80 graphies ; le protocole accepte une limite
de 0 à 200. `totalEntries` désigne les notices du lexique, pas un comptage des
résultats de la recherche. Les formes fléchies font partie de cet ensemble.

Les nouvelles recherches partagent un budget de deux secondes pour l’ensemble
de leurs étapes SQL. Un motif trop large est refusé avec un message invitant à le préciser ;
aucune liste interrompue n’est présentée comme complète. Les valeurs sont
paramétrées et les recherches FTS ne reçoivent jamais la syntaxe brute saisie.
Les rimes restent fondées sur les prononciations disponibles ; elles ne
constituent pas une évaluation métrique des vers.
