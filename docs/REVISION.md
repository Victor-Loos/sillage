# Révision structurelle locale

Le moteur conserve Grammalecte pour les erreurs grammaticales et orthographiques.
Une couche Sillage distincte propose quatre repères de relecture, de catégorie
`style`, de sévérité `info`, de source `Sillage`. Ils n’ont aucune suggestion de
remplacement (`suggestions: []`). Leur formulation invite à vérifier le contexte :
une construction repérée n’est pas une faute.

## Identifiants pour les filtres de l’interface

- `SILLAGE_PASSIVE_CANDIDATE` → guide `passif-et-agent` : construction passive possible.
- `SILLAGE_DOUBLE_NEGATIVE` → guide `negations-combinees` : négations combinées.
- `SILLAGE_NOMINAL_CIRCUMLOCUTION` → guide `locutions-nominales` : locution nominale.
- `SILLAGE_IMPERSONAL_INTRO` → guide `introductions-impersonnelles` : introduction impersonnelle.

Les quatre identifiants peuvent alimenter la vue Style actuelle et des filtres
spécialisés. Aucun nouveau champ du protocole n’est nécessaire. `checkStyle: false`
les désactive ; `ignoredRules` accepte leur ID simple ou qualifié, par exemple
`Sillage:SILLAGE_PASSIVE_CANDIDATE`. Les options ne persistent pas d’une requête à
l’autre. `checkTypography` ne contrôle pas ces repères. Les mots ignorés restent
un réglage orthographique et lexical, sans neutraliser une construction entière.

## Méthode et limites

Les motifs travaillent sur une copie NFC et conservent une correspondance vers
les frontières du texte source. Les plages publiques restent exprimées en UTF-16,
y compris après emoji, CRLF et accents décomposés. Le texte original n’est pas
modifié. Les motifs ne traversent pas les retours à la ligne ou la ponctuation
interne pour relier artificiellement des fragments.

Le passif exige une forme d’`être` reconnue par le motif et un participe que le
vrai dictionnaire Grammalecte analyse comme forme d’un verbe transitif direct.
Le code exploite `:Q` et la position de transitivité des informations verbales
Grammalecte 2.3.0 ; il ne devine jamais un participe d’après `-é`, `-i` ou `-u`.
Un complément immédiatement introduit par `par` fournit un indice supplémentaire.
Sans cet indice, seuls vingt lemmes d’action explicites sont retenus : envoyer,
valider, approuver, publier, rédiger, signer, voter, examiner, traiter, fabriquer,
construire, transmettre, annoncer, accepter, refuser, livrer, recevoir, prendre,
élire et détruire. Le terme « candidat » reste indispensable : un indice local ne
prouve pas l’analyse syntaxique de la phrase entière.

Des listes conservatrices écartent notamment les lectures courantes d’état
(fatigué, intéressé, ouvert, fermé…) et les temps actifs de mouvement ou de
changement (arrivé, parti, descendu, passé, devenu…). Les constructions
pronominales immédiatement reconnaissables sont exclues. Cela assume des faux
négatifs : « la porte a été fermée » et « le meuble est descendu par les déménageurs »
ne sont pas signalés. « La statue fut sculptée par une artiste » et « les lettres
ont été envoyées » sont des candidats. Certains temps composés, adverbes,
compléments d’agent en `de`, inversions et formes négatives ne sont pas couverts.
La liste d’adverbes intermédiaires est limitée à bien, déjà, récemment, finalement
et également (deux au maximum). Si le dictionnaire manque ou échoue, le repérage
passif s’abstient ; les trois autres repères restent locaux et disponibles.

La négation combinée cherche `ne` ou `n’`, un à quatre mots, puis `pas` suivi de
`sans`, d’un des mots impossible/inutile/invraisemblable/inconcevable, ou de
`ne pas`/`ne jamais`. Il n’y a aucune classification automatique de tous les mots
commençant par `in-`. La négation simple, `ni… ni`, la restriction `ne… que` et le
`ne` explétif ne constituent pas des alertes à eux seuls. Une litote peut être
voulue ; « pas impossible » ne signifie pas « certain ». Le motif ne détermine
ni les valeurs de vérité ni la portée de toutes les négations imbriquées.

Les locutions nominales sont une liste fermée : procéder à la/une vérification,
analyse ou évaluation ; effectuer/réaliser ces opérations ; assurer/effectuer la
mise en place ou en œuvre ; faire l’objet d’une analyse, évaluation ou vérification.
Le motif couvre l’infinitif, des présents explicites et le participe masculin
singulier de ces verbes supports. Il n’analyse pas les nominalisations à partir
des suffixes des noms et ne prétend pas couvrir tous les temps. Un nom de livrable
ou une responsabilité de coordination peut justifier pleinement la locution.

Les introductions couvrent `il est à noter/souligner/rappeler que`,
`il convient de noter/souligner/rappeler que` et
`il importe de noter/souligner/rappeler que`. La présence finale de `que` évite
notamment de confondre « il est à noter sur la liste » avec ce motif. Les autres
phrases avec `il`, les verbes météorologiques et l’obligation « il faut » restent
hors de cette liste. Une suppression pourrait effacer une insistance utile.

Ces repères ne constituent aucune analyse exhaustive du ton, de la logique,
des subordonnées ou des intentions. Aucun agent, degré de certitude ou lien
causal n’est inventé pour produire une version dite corrigée. Les règles de
correction, de concision et de répétition existantes restent en place.

## Guides originaux et provenance

Cette étape a porté le catalogue de **42 à 58 articles** : les 42 articles initiaux et leurs
identifiants/alias sont conservés à l’identique. Les 16 ajouts comportent chacun
au moins 188 mots de corps et trois exemples originaux, soit 3 189 mots de corps
supplémentaires. Outre les quatre guides liés aux repères, ils traitent de portée
des restrictions, références pronominales, certitude, causalité, connecteurs,
parallélisme des listes, chaînes de compléments, progression de l’information,
consignes conditionnelles, quantités, ne explétif et agent du gérondif.
L’étape d’inspection approfondie ajoute ensuite 20 articles originaux, sans
modifier les 58 précédents : le catalogue compte désormais **78 guides**.
Voir [DEEP-ANALYSIS.md](DEEP-ANALYSIS.md).

Les textes sont rédigés pour Sillage, sous la licence du catalogue CC BY-SA 4.0.
Ils ne reproduisent ni ne paraphrasent des guides propriétaires. Les références
servent à vérifier les points linguistiques particuliers ; les conseils de
relecture et les exemples sont originaux. Les nouveaux champs `sourceURLs` et
`provenance` restent dans le JSON source ; le chargeur renvoie toujours seulement
les six champs publics `GuideArticle`. Aucun téléchargement n’a lieu à l’analyse
ou à la consultation. La recherche et les alias existants sont conservés.

Références primaires consultées en ligne le 23 octobre 2026 :

- [OQLF, phrase passive](https://vitrinelinguistique.oqlf.gouv.qc.ca/22950/la-grammaire/la-grammaire-actuelle/la-phrase/phrase-a-la-forme-passive) : structure et rôle de l’agent.
- [OQLF, litote](https://vitrinelinguistique.oqlf.gouv.qc.ca/23201/la-redaction-et-la-communication/figures-de-style/figures-jouant-sur-le-sens/la-litote) : négation grammaticale et négation lexicale, nuance stylistique.
- [Bureau de la traduction, noms et verbes](https://nos-langues.canada.ca/fr/cles-de-la-redaction/communication-claire-remplacez-les-noms-par-des-verbes) : constructions nominales en rédaction claire.
- [OQLF, forme impersonnelle](https://vitrinelinguistique.oqlf.gouv.qc.ca/fiche-gdt/fiche/26571017/phrase-de-forme-impersonnelle) : distinction avec les verbes essentiellement impersonnels.
- [Bureau de la traduction, ne explétif](https://nos-langues.canada.ca/fr/cles-de-la-redaction/ne-expletif) : absence de valeur négative et contextes d’emploi facultatif.
- [Université Côte d’Azur, gérondif](https://ameliorer-ses-ecrits.univ-cotedazur.fr/wp-content/ressources/PHRASES.publi/auroraW/co/07_DifficultesGerondif.html) : rattachement de l’agent et ambiguïtés.

## Vérification

`python3 -m unittest discover -s engine/tests -v` comprend les cas français
positifs et négatifs, les participes irréguliers, les adjectifs et temps actifs,
les négations ordinaires et explétives, les accents décomposés, les plages UTF-16,
les options, les IDs ignorés simples/qualifiés, le moteur absent, un échec de
morphologie, les liens vers les guides et la recherche locale. Cette validation
backend ne constitue pas un essai de l’interface native sur Mac.

Validation globale du 23 octobre 2026 : **132 tests exécutés, 131 réussis, 1 ignoré** (inférence
réelle optionnelle, runtime et modèle de test non configurés). Les 11 tests du
nouveau module `test_revision_patterns.py` passent. `git diff --check` ne relève
pas d’erreur dans les fichiers attribués ; une comparaison JSON avec la version
initiale confirme que les 42 articles préexistants sont inchangés.
