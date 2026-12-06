> Relevé historique du client natif. Les chemins source sont désormais dans
> `apps/macos` et `engine` ; la migration du dépôt ne constitue pas une nouvelle
> validation de l’interface sur Mac.

# Audit des performances, 23 octobre 2026

Plusieurs coûts évitables ont été reproduits et corrigés. La comparaison porte
sur le commit `e58d596` et les optimisations qui suivent. Les modèles, corpus,
limites de requêtes et règles linguistiques ne sont pas allégés pour ces gains.
Les mesures ci-dessous ne représentent pas des latences macOS.

## Conditions de mesure

Linux WSL2 x86_64, Intel i5-10210U, environ 7,6 Gio de RAM visible,
Swift 6.0.3, Python 3.12.3 sans optimisation, SQLite 3.45.1. L'hôte est partagé :
les valeurs varient selon sa charge. Aucun document personnel ni appel API ;
aucune inférence 8B ni mesure Metal pendant cet audit.

Swift est compilé avec `-O` ; le benchmark du formatage ajoute
`-whole-module-optimization`. Une chauffe précède chaque cas de formatage,
puis sept passages sont mesurés, avant et après sur le même hôte. Les premières
séries de trois passages étaient plus bruitées sur les petits cas. Le transport
et le stockage utilisent un scénario complet par version : ils ne sont donc
pas des distributions de latence. Les mesures Python sont les médianes de six
passages chauds alternant les deux versions.

## Mesures portables Swift

| Scénario | Avant | Après |
| --- | ---: | ---: |
| Validation de 27 000 unités UTF-16, 1 000 styles | 9,31 ms | 1,88 ms |
| Validation de 405 000 unités UTF-16, 15 000 styles | 132,62 ms | 28,90 ms |
| Une édition sur ce dernier document | 385,50 ms | 103,01 ms |
| 20 corrections groupées, 135 000 unités UTF-16, 5 000 styles | 1 968,67 ms | 36,13 ms |
| 8 sauvegardes parmi 21 documents de 74 000 octets | 219,71 ms | 62,18 ms |
| 3 réponses JSONL, chacune avec un texte de 1 Mio UTF-8 | 3 345,15 ms | 41,95 ms |

Les documents synthétiques contiennent des accents décomposés, des emoji,
des styles alternés, des titres et un dernier paragraphe vide distinct.
Les empreintes des résultats avant/après concordent pour tous les cas de
formatage. Des tests distincts comparent complètement texte, styles et
paragraphes, y compris les insertions et suppressions de LF/CRLF.

Le scénario de sauvegarde comprend l'écriture atomique et la mise à jour de
l'historique ; il exclut le rendu SwiftUI. Le transport utilise le vrai
`EngineClient` avec un serveur Python de recette, des fragments de 8 192 octets
et un démarrage effectué avant le chronométrage. Le Mio désigne le texte utile,
hors enveloppe JSON. Ce n'est pas le temps d'une correction Grammalecte.

## Mesures sur les corpus réels

Le corpus contient 2 112 393 notices. Les requêtes suivantes conservent les
mêmes résultats JSON avant et après les changements.

| Scénario | Avant | Après |
| --- | ---: | ---: |
| Repérage des passifs, 200 000 caractères | 286,09 ms | 200,55 ms |
| Analyse avec règle orthographique ignorée, 3 400 caractères | 166,09 ms | 110,62 ms |
| Usages de « amour », sélection bornée à 1 000 exemples, limite 60 | 171,27 ms | 93,05 ms |
| Usages de « café », mêmes limites | 176,65 ms | 118,86 ms |
| Anagramme à joker `ch?t`, limite 60 | 144,96 ms | 0,38 ms |
| Anagramme à deux jokers `ch??`, limite 60 | 14,42 ms | 1,10 ms |
| Lettres requises `ee`, vedettes de 5 à 7 lettres, limite 60 | 747,32 ms | 366,23 ms |

Le repérage des passifs ne copie plus de suffixe à chaque candidat : le cas
de 200 000 caractères copiait auparavant 689 624 136 caractères au total.
Les anagrammes interrogent l'index existant `entries_signature`, sans nouvel
index ni modification du corpus.

Sur quatre requêtes de 104 999 caractères introduisant chacune 3 000 mots
distincts, le cache morphologique retenait auparavant 12 000 mots à la fin.
Il en retient maintenant 3 000 après purge au dépassement du seuil de 8 192.
Les allocations retenues suivies par `tracemalloc` passent dans ce cas de
4,77 à 1,19 Mo. Le seuil s'applique entre opérations ; une opération bornée peut
le dépasser. Les changements de dictionnaire continuent d'invalider le cache.

## Corrections et contrôles

- Transport : lecture linéaire des fragments JSONL, limites et Unicode conservés.
  Un nouveau moteur attend la récupération du précédent pour éviter de charger
  deux modèles pendant son arrêt.
- Autosauvegarde : validation après le délai de regroupement, historique mis à
  jour par document, suppression des décodages inutiles des anciennes révisions.
- Formatage : validation des paragraphes en un parcours, sans clés texte ni
  expression régulière par couleur ; styles des corrections groupées remappés
  ensemble si les LF ne changent pas. Sinon, la sémantique successive est gardée.
- Éditeur : cache par révision de formatage, annotations invalidées selon leurs
  entrées, suppression des captures complètes lors d'une simple sélection.
  Les gardes IME, document et fraîcheur sont conservées ; layout ciblé.
- Vues : résolution linéaire des têtes syntaxiques, comptages des homographes
  en une passe, regroupements réutilisés et longues listes paresseuses.
- Reformulation : moins d'allocations par caractère, raccourci pour texte
  identique et propagation de l'annulation au calcul de comparaison.
- Moteur : décodage unique des notices d'usage, tokens réutilisés et calcul
  orthographique évité lorsque sa règle est explicitement ignorée.
- Fichiers et règles : lectures, écritures, parcours de dossiers et règles
  personnelles hors du thread principal. La contre-revue a reproduit un ancien
  export annulé écrasant un export plus récent. Les exports Swift et rapports
  partagent maintenant un acteur sans suspension pendant l'écriture atomique.
  Deux tests vérifient l'ordre après annulation et le rejet avant écriture.

Validation finale : **133 tests Swift réussis ; 235 tests Python exécutés,
234 réussis et 1 test d'inférence optionnel ignoré**. Le cœur compile en Swift 6
strict. Les branches macOS arm64/x86_64 passent l'analyse syntaxique. Les tests
AppKit ajoutés sont conditionnels et ne sont pas exécutés sous Linux.

## Coûts et validations encore ouverts

Grammalecte reste le coût dominant sur les longs textes. Le serveur JSONL traite
les requêtes successivement et matérialise encore la réponse avant son contrôle
de taille final. Le client écarte les résultats périmés et annule les calculs,
sans pouvoir interrompre toute opération native en plein milieu.

L'historique initial charge et conserve encore le texte de tous les documents.
Le coût répété à chaque sauvegarde est supprimé ; la mémoire de démarrage reste
proportionnelle à la bibliothèque. Des résumés paginés et un chargement à
l'ouverture seraient une évolution pour de très grandes bibliothèques.

Une mutation riche exige encore une capture du formatage AppKit. Les imports
riches et l'impression comportent aussi du travail AppKit. Les modèles sont
chargés à la demande puis libérés : le coût de démarrage est conservé pour
rendre leur mémoire au système entre utilisations.

Sur le M1 16 Go : compiler en release, mesurer frappe, sélection, défilement,
undo/redo, IME et autosauvegarde avec un texte long et un document riche ;
contrôler ensuite mémoire et latence des analyses syntaxiques et de l'inférence
8B. Aucune fluidité native ou performance Metal n'est validée par cet audit Linux.

## Reproduire

```sh
# Swift/Python nécessaires ; comparaison avec e58d596, sans modèle lancé.
tools/benchmark-performance.sh

# Corpus locaux préparés nécessaires ; aucun téléchargement ni appel API.
python3 tools/benchmark-engine.py --repeat 3
python3 tools/benchmark-engine.py --group storage --repeat 1
python3 tools/benchmark-lexicon.py --repeat 3
```

`SILLAGE_PERF_SWIFTC` choisit le compilateur et `SILLAGE_PERF_BASE` la révision
de comparaison. Les sorties JSON vont dans `.cache/`, ignoré par Git. Pour sept
passages du seul formatage, compiler `tools/benchmark-core.swift` avec les sources
du cœur et les options de son en-tête, puis lancer avec `--repeat 7 --bulk`.
Comparer aussi les résultats, pas seulement les durées. Aucun seuil temporel
de ces benchmarks n'est une assertion de CI.
