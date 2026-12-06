# Sillage : protocole JSONL du moteur local

Application macOS 14+, SwiftUI et AppKit exclusivement. Éditeur copier-coller, correcteur, dictionnaires, guides, statistiques, filtres de révision et reformulation locale optionnelle. Aucune intégration dans les applications tierces. Ne pas reprendre les contenus ou assets propriétaires d’Antidote. Interface française professionnelle inspirée de son organisation à trois volets.

Évolution explicitement demandée : une API compatible OpenAI est aussi proposée
pour la reformulation. Cette option est traitée dans le client Swift, sans
transmettre de clé au moteur Python. Le fournisseur local est sélectionné par
défaut ; aucune requête API, aucun repli et aucune nouvelle tentative ne sont
automatiques. Le clic Reformuler en mode API est le déclencheur du transfert.
La correction, les dictionnaires et les guides restent locaux dans les deux modes.
Voir `apps/macos/Sources/SillageCore/RemoteRewriteClient.swift` et `apps/macos/docs/API.md`.

## Organisation des fichiers

- `apps/macos/Sources/SillageApp/` : interface AppKit/SwiftUI et état des documents.
- `apps/macos/Sources/SillageCore/` : types publics, client JSONL, transport API et sauvegardes.
- `engine/sillage/` : correction, lexique, usages attestés, guides, DOCX et reformulation locale.
- `tools/` : préparations communes ; `apps/macos/tools/` : assemblage du bundle ; `resources/` : corpus et provenance.

Lors d’un travail parallèle, attribuer explicitement les fichiers à chaque tâche
pour éviter les modifications concurrentes. Les anciens périmètres d’agents ne
constituent pas une restriction permanente de l’architecture.

## Protocole du moteur local

`python3 engine/sillage/server.py --stdio --data-dir PATH` lancé à la première requête de chaque client puis réutilisé ; une requête JSON par ligne sur stdin, une réponse JSON par ligne sur stdout ; logs exclusivement stderr. Les op sont exécutées séquentiellement. La requête a `{ "id": "uuid", "op": "analyze", "params": {...} }`. Réponse `{ "id": "uuid", "result": ... }` ou `{ "id": "uuid", "error": {"code":"...", "message":"..."} }`. Une entrée JSON incorrecte ne tue pas le processus. Ajouter aussi `--request JSON` pour tests/CLI.

La sérialisation vaut pour chaque connexion. `LocalEngineClients` regroupe
quatre clients paresseux : interactif (correction, dictionnaires, guides et
documents), syntaxique, génératif et révision de dossier. Une analyse syntaxique
longue ne doit pas occuper la file interactive. Reformulation et revue du sens
partagent le même client génératif pour ne pas charger deux modèles GGUF
simultanément. L’arrêt de l’application attend la terminaison des quatre clients.

Budget de requête : JSON UTF-8 strictement inférieur à 2 000 000 octets, hors
LF de transport. Budget de réponse par défaut : 16 Mio, également hors LF.
Un résultat trop grand est remplacé intégralement par `RESPONSE_TOO_LARGE` ;
aucun fragment de résultat n’est présenté comme complet et la connexion reste
utilisable. Une erreur de sérialisation produit une réponse `INTERNAL_ERROR`.

### analyze

Params `{text:String, options:{language:"fr", reform1990:Bool, checkStyle:Bool, checkTypography:Bool, ignoredWords:[String], ignoredRules:[String]}}`. Offsets **UTF-16** exclusivement pour NSTextView et NSRange. Résultat :

```
{issues:[{id:String,ruleID:String,category:String,severity:String,start:Int,length:Int,message:String,explanation:String,suggestions:[String],source:String,guideID:String?}],
statistics:{characters:Int,charactersWithoutSpaces:Int,words:Int,sentences:Int,paragraphs:Int,readingMinutes:Double,averageSentenceLength:Double,readability:Double,uniqueWords:Int,lexicalDiversity:Double},
repetitions:[{word:String,count:Int,ranges:[{start:Int,length:Int}]}],
engine:{name:String,version:String,available:Bool,message:String?}}
```

category parmi `spelling,grammar,typography,style,repetition,inclusive`; severity parmi `error,warning,info`. Ignored words/rules effectifs. Pas de résultat grammatical factice lorsque Grammalecte est absent ; l’état moteur le dit.

### lookup / search

`lookup` params `{word:String}` => `{entries:[LexicalEntry],source:String,totalEntries:Int}`.
`search` params `{query:String,limit:Int=30,mode:String="prefix"}` => `{words:[String],totalEntries:Int}`.
Modes `prefix`, `contains`, `rhyme`, `anagram`, `exact`, `suffix`, `pattern`,
`anagram_wildcard`. `totalEntries` désigne la taille du lexique, pas le nombre
de résultats de la recherche. Limite : 0 à 200 résultats.

`pattern` compare le mot entier, avec `*` (zéro ou plusieurs caractères) et `?`
(un caractère) ; les crochets sont littéraux. `suffix` est littéral, y compris
pour les caractères `*` et `?`. `anagram_wildcard` accepte au plus deux `?`,
remplaçant chacun une lettre de a à z après normalisation ; les ligatures
comptent comme dans les anagrammes ordinaires (`œ` devient `oe`). Les nouvelles
recherches SQL sont bornées en temps et renvoient une erreur explicite plutôt
qu’une liste partielle après interruption. Voir `docs/SEARCH.md`.

LexicalEntry : `{id:String,word:String,partOfSpeech:String,gender:String?,pronunciation:String?,definitions:[String],examples:[String],synonyms:[String],antonyms:[String],etymology:String?,related:[String],forms:[{form:String,tags:[String]}],source:String,sourceURL:String?,license:String}`. Toutes les listes peuvent être vides ; ne pas inventer les données absentes. Conserver les sources et licences. Données françaises avec définitions françaises ; recherche accent-insensible et fallback formes fléchies.

### lexical_details

Params `{word:String,entryID:String?,limit:Int=60}` =>

```
{word:String,
 families:[{word:String,relation:String}],
 citations:[{text:String,reference:String,sourceURL:String?,entryWord:String}],
 cooccurrences:[{word:String,count:Int,examples:[String]}],
 source:String,license:String,scope:String,message:String?}
```

Relations et citations sont limitées à l’article `entryID` sélectionné, quand il
est fourni. Les relations conservent leur type : un apparenté lexical n’est pas
une preuve de parenté morphologique. Une citation possède une référence réelle ;
son lien mène à l’article qui la transmet, pas nécessairement à l’œuvre citée.
Les cooccurrences portent sur les exemples du corpus, tous homographes confondus
si l’index est présent. Comptes exacts dans au plus 1 000 premiers exemples
correspondants, sans analyse syntaxique ni fréquence générale du français.
60 résultats maximum par rubrique, deux exemples par cooccurrence. `scope` et
`message` rendent les bornes et le repli sur la notice consultables dans l’UI.
Index optionnel `usage.sqlite3`, vérifié contre la provenance du lexique courant.
Voir `docs/USAGES.md` et `resources/usage-report.json`.

### import_document

Params `{path:String}` => `{text:String,format:String,warnings:[String],formatting:DocumentFormatting?}`.
Chemin local explicitement choisi par l’utilisateur ; DOCX uniquement. Extraction
du corps Word et de ses styles pris en charge, tableaux convertis en texte,
sans charger de ressource externe. Les éléments non importés sont signalés. Les erreurs de
lecture portent le code `DOCUMENT_IMPORT_FAILED` ; paramètres invalides :
`INVALID_PARAMS`. Archives et XML bornés, DTD et entités rejetées. Voir
`docs/DOCUMENTS.md` et `docs/RICH-DOCUMENTS.md`. Les exports
TXT/Markdown/RTF/HTML sont réalisés par Swift.

### export_document

Params `{path:String,text:String,formatting:DocumentFormatting?}` =>
`{path:String,format:"docx",warnings:[String]}`. Export DOCX déterministe et
atomique ; validation des styles et de l’identité UTF-16 avant écriture.
`DocumentExportRequest.validate()` borne le JSON encodé ; le transport JSONL
rejette également toute requête de 2 000 000 octets ou plus avant de lancer le
moteur. Voir `docs/RICH-DOCUMENTS.md` pour le schéma et les limites des styles.

### explore_search / lexical_profile

`explore_search` params `{query:String="",mode:String="prefix",filters:Object={},limit:Int=60}`
retourne `ExplorerSearchResult` : mots, source, licence, portée, disponibilité,
troncature et taille du corpus. Quatorze modes et 30 capacités combinables,
200 résultats maximum, 2 secondes et 12 millions d’instructions SQLite.

`lexical_profile` params `{word:String,entryID:String?,limit:Int=40}` retourne
`LexicalProfile` : choix de notices, histoire sourcée, sens/registres et
fréquences Lexique. `entryID` isole l’histoire de l’homographe choisi ; les
fréquences conservent leur portée orthographique et grammaticale. Les dates
restent des mentions incertaines, pas des premières attestations établies.
Index `explorer.sqlite3` ouvert en lecture seule, sans reconstruction automatique.
Schémas complets, filtres et sources : `docs/EXPLORER.md`.

### syntax

Params `{text:String,profile:"accurate"|"balanced"="accurate"}` =>
`{available:Bool,engine:String,model:String?,message:String?,sentences:[SyntaxSentence]}`.
Chaque phrase contient `id,start,length,text,tokens`. Un token contient
`id,form,lemma,upos,xpos,features,head,relation,start:Int?,length:Int?`.
Identifiants et têtes locaux à la phrase ; tête 0 pour la racine. Plages UTF-16
dans le texte inchangé, nulles pour les tokens sans alignement exact.
12 000 unités UTF-16, 4 000 tokens, 512 phrases ; délais 120 s / 45 s selon le
profil. Aucun repli entre modèles. Le client peut donner un délai de 180 s
pour cette requête sans changer le délai des autres opérations.
Worker hors ligne éphémère, mémoire libérée après chaque requête.
Voir `docs/SYNTAX.md` et `SyntaxResult.validateStructure(in:)`.

### review

Params `{text:String,modelPath:String?,runtimePath:String?}` =>
`{observations:[SemanticObservation],model:String,local:true,limitations:[String]}`.
Modèle GGUF local, même runtime isolé que la reformulation ; aucune clé/API.
12 observations maximum, catégories `ambiguity,logic,tone,reference,certainty,consistency`,
niveau `candidate`. Chaque observation a `id,kind,level,quote,start,length,related,
explanation,question` ; chaque preuve secondaire contient `quote,start,length`.
Les positions sont calculées à partir de citations uniques du texte, jamais
acceptées du modèle. Une preuve absente, répétée ou partiellement normalisée
est rejetée. JSON sous schéma, taille bornée ; aucune correction automatique.
Voir `docs/DEEP-ANALYSIS.md` et `SemanticReviewResult.validateEvidence(in:)`.

### conjugate

Params `{verb:String}` => `{verb:String,tables:[{mood:String,tense:String,forms:[{pronoun:String,form:String}]}],source:String}`. Utiliser le conjugueur Grammalecte si disponible (agent moteur fournit cette fonction dans analysis.py ; lexicon peut fournir fallback données).

### guides

Params `{query:String?}` => `{articles:[{id:String,title:String,category:String,summary:String,body:String,examples:[String]}]}`. Articles originaux de qualité, interrogeables ; identifiants compatibles guideID.

### status

Params `{}` => `{engine:{name:String,version:String,available:Bool,message:String?},lexicon:{entries:Int,path:String,source:String},rewrite:{available:Bool,model:String?,message:String?}}`.

### rewrite

Params `{text:String,mode:String,modelPath:String?,runtimePath:String?}` => `{text:String,model:String,local:Bool}` ; modes `clarity,shorter,formal,inclusive,polish,moderate`. Aucune requête cloud. Runtime llama.cpp local uniquement (`llama-server` lancé par le moteur sur loopback, variable SILLAGE_LLAMA_SERVER), entrée GGUF choisie par l’utilisateur ; sinon erreur explicite. Pas de pseudo-reformulation par remplacement naïf.

Pour `rewrite` et `review`, `runtimePath` est facultatif et limité à 4 096
caractères ; un chemin explicite doit être non vide. Il remplace, pour cette
requête seulement, le runtime par défaut ou hérité de `SILLAGE_LLAMA_SERVER`.
Un choix explicite invalide ne provoque aucun repli. Le client transmet un
instantané du réglage courant, sans modifier l’environnement global de l’app.
Les redirections HTTP du runtime sont refusées, y compris sur `/health`.
Seule une réponse terminée par `finish_reason: "stop"`, sans refus, appel d’outil
ni fonction, est acceptée ; un texte présent dans une réponse incomplète ne
constitue pas une reformulation ou un rapport utilisable.

`polish` effectue des retouches minimales en conservant structure, style et sens.
`moderate` atténue un ton abrupt sans supprimer la critique, changer les faits
ni inventer un accord ou un engagement. Les mêmes consignes s’appliquent dans
le client API Swift. Ce sont des instructions au modèle, pas une garantie de
fidélité sémantique. Voir `docs/REWRITE-MODES.md`.

## Types Swift publics (agent Swift)

`IssueCategory`, `IssueSeverity`, `TextRange`, `WritingIssue`, `TextStatistics`, `Repetition`, `EngineInfo`, `AnalysisResult`, `LexicalEntry`, `WordForm`, `LookupResult`, `SearchResult`, `ConjugationForm`, `ConjugationTable`, `ConjugationResult`, `GuideArticle`, `GuidesResult`, `EngineStatus`, `LexiconStatus`, `RewriteStatus`, `AnalysisOptions`, `RewriteResult`. Codable, Sendable, Hashable si possible. WritingIssue : Identifiable ; GuideArticle et LexicalEntry aussi. Enum raw values ci-dessus ; labels français exposés via `label`.

`public actor EngineClient` : `init(pythonURL:URL,scriptURL:URL,dataDirectory:URL)` ; méthodes `analyze(text:String,options:AnalysisOptions) async throws -> AnalysisResult`, `lookup(word:String)`, `search(query:String,mode:String,limit:Int)`, `conjugate(verb:String)`, `guides(query:String)`, `status()`, `rewrite(text:String,mode:String,modelPath:String?,runtimePath:String?=nil)` ; méthodes async throws retournent types correspondants. `shutdown()`.

Extensions : `lexicalDetails(word:String,entryID:String?=nil,limit:Int=60)` retourne
`LexicalDetails` ; `importDocument(path:String)` retourne `DocumentImportResult`.
`exploreSearch`, `lexicalProfile`, `syntax`, `semanticReview` et `exportDocument`
exposent les opérations ci-dessus. Les modèles de résultats sont publics,
`Codable`, `Sendable` et `Hashable`. `DocumentExportFormat` décrit les cinq
formats ; DOCX passe par le moteur local, les autres par les codecs Swift.

`public struct DocumentSnapshot: Codable, Identifiable, Sendable` : id UUID,
title String, text String, updatedAt Date, formatting DocumentFormatting? = nil.
Les anciens documents restent lisibles. `public actor DocumentStore`
init(directory:URL), list() throws -> [DocumentSnapshot], save(_:) throws,
delete(id:UUID) throws. Sauvegarde atomique et récupération après corruption.
`TextMutation.applying(issue:WritingIssue,replacement:String,to:String) throws -> String`
et applyAll non-chevauchant testés emoji/UTF16.

`DocumentFormatting.replacingAll(_:[TextReplacement]) throws` utilise les
coordonnées UTF-16 initiales, refuse les chevauchements et conserve les styles
et paragraphes. Les corrections sans changement de LF sont regroupées ; les
autres conservent la sémantique d'applications successives de droite à gauche.
Les limites de complexité et contrôles scalaires restent appliqués.

## Validation

Tests Python unittest (sans dépendance externe) pour erreurs françaises réelles et Unicode. Tests Swift pour mutations UTF16, sérialisation et persistence ; pas d’exigence SwiftUI sous Linux. Le parent s’occupe du script d’app .app bundlant Python et ressources. Ne jamais annoncer une compilation macOS réalisée sous Linux.
