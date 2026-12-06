# Documents enrichis locaux

## Intégration du moteur

Le dispatch JSONL `export_document` reçoit les paramètres
`{path: String, text: String, formatting: DocumentFormatting?}` ; résultat
`{path: String, format: "docx", warnings: [String]}`.
Fonction Python : `sillage.document_export.export_document(path, text, formatting=None) -> dict`.
Les erreurs `DocumentExportError` portent `code = "DOCUMENT_EXPORT_FAILED"`.
Les types invalides du protocole restent `INVALID_PARAMS`.
Wrapper Swift :
`EngineClient.exportDocument(path: String, text: String, formatting: DocumentFormatting? = nil) async throws -> DocumentExportResult`.
`importDocument(path:)` reste inchangé ; `DocumentImportResult` ajoute
`formatting: DocumentFormatting? = nil`.

Le modèle JSON portable v1 contient `sourceText` (chaîne source exacte), `spans`
et `paragraphs`. Les plages utilisent `{start: Int, length: Int}` en unités UTF-16.
Un span contient `start`, `length`, `style` ; style a des champs facultatifs
`bold`, `italic`, `underline`, `strikethrough` (Bool), `fontFamily` (String),
`fontSize` (Double, points), `foregroundColor` ("#RRGGBB").
Un paragraphe contient `start`, `length`, et les champs facultatifs `alignment`
(`left`, `center`, `right`, `justified`), `headingLevel` (1…6), `listKind`
(`bullet`, `ordered`), `listLevel` (0…8).
Le document vide et le dernier paragraphe après un LF peuvent porter une plage
de longueur zéro, à la fin exacte du texte, avec leurs propres propriétés.
Les spans et paragraphes sont triés et non chevauchants. Les paragraphes suivent
les limites des lignes ; aucune plage ne coupe une paire de substituts UTF-16.
L'identité du texte compare les unités UTF-16 (NFD et NFC restent distincts).
Une mise en forme périmée est refusée à l'export et ignorée dans les sauvegardes.

La requête d'export complète doit tenir sous la limite JSONL de 2 Mo, avec une
marge de 64 Kio pour l'enveloppe du protocole. Le client de l'interface mesure le
JSON encodé avant l'envoi et propose d'exporter un extrait ou TXT/RTF/HTML si la
limite est dépassée ; aucun texte ni style n'est tronqué silencieusement.

## Périmètre

Styles pris en charge : gras, italique, souligné simple, barré, famille/taille
et couleur de police, alignements, titres 1–6 et listes simples. DOCX utilise
ZIP et XML de la bibliothèque standard, sans téléchargement ni ressource externe.
Le document reste du texte accompagné de styles ; analyses et corrections
utilisent exactement ce texte et ses offsets UTF-16. Les décorations de
correction restent des attributs temporaires du gestionnaire de disposition et
n'entrent jamais dans les sauvegardes, le presse-papiers ou les exports.

La pagination exacte de Word, les tableaux éditables, notes, commentaires,
révisions historiques, images, objets et liens actifs ne sont pas reproduits.
Les contenus non importés sont signalés. Les suppressions suivies sont ignorées
et les insertions sont acceptées, comme dans l'import précédent.

La validation AppKit réelle (IME, copier/coller, undo, dialogues) et la compilation
de types de la cible macOS exigent un Mac ; l'analyse syntaxique sous Linux ne
les remplace pas.

## API et stockage Swift

`DocumentFormatting(sourceText:spans:paragraphs:)`, `DocumentTextStyle`,
`DocumentStyleSpan`, `DocumentParagraph`, `DocumentAlignment` et
`DocumentListKind` sont publics, Codable, Sendable et Hashable.
`validated(for:)` rejette les plages chevauchantes, coupant un scalaire,
hors texte ou portant sur une autre version, les styles invalides et plus de
20 000 spans/paragraphes. `replacingCharacters(in:with:)` remappe les plages
UTF-16 et transmet au remplacement le style de son premier caractère ;
`updatingText(to:)` calcule une mutation minimale pour les autres éditions.
Les corrections typographiques multiples remappent chacune de leurs plages
séparément pour conserver les styles entre deux corrections.
Un remplacement de texte sans style ne récupère pas celui du caractère
précédent ; cet héritage au bord d'un span est réservé à l'insertion.
La suppression d'un paragraphe entier conserve les propriétés du paragraphe
survivant. L'import Word résout les inversions de gras/italique/barré dans les
définitions de styles et les retraits explicites de titre ou de liste hérités.

`DocumentSnapshot` ajoute `formatting: DocumentFormatting? = nil` à la fin de
son initialiseur. Les anciens JSON se décodent sans ce champ. L'init, l'écriture
et la lecture du magasin écartent les styles dont la source ou les plages sont
invalides ; le texte reste sauvegardé. Les backups conservent le JSON complet de
la révision précédente. Le client d'interface accepte une capture d'attributs
uniquement si l'UUID du document et ses unités UTF-16 correspondent encore.
Une commande de mise en forme mémorise aussi sa sélection et refuse d'agir si
elle a changé. Les captures différées vérifient de nouveau le document.

`DocumentExportFormat` ajoute `.docx`. Sa méthode texte seul
`data(for:) throws -> Data` lève `DocumentExportError.requiresLocalEngine`
pour DOCX : aucun fichier de texte déguisé en DOCX n'est produit. Les exports
riches RTF/HTML de l'application passent par `RichDocumentCodec` (AppKit,
macOS uniquement). `DocumentExportRequest.validate()` mesure le payload JSON
encodé avant l'appel du moteur. L'interface et le wrapper
`EngineClient.exportDocument` appellent cette validation, y compris pour les
usages du client hors de l'interface.

Le pont AppKit public testable est dans `RichDocument.swift` :
`RichDocumentCodec.attributed(text:formatting:size:)`, `formatting(_:)`,
`sanitized(_:)`, `pasted(from:)`, `copy(_:to:)` et
`html(text:formatting:)`. `RichHTMLDocumentImport.attributed(from:)` traverse un
arbre HTML local sans WebKit. Les DTD non triviales et entités sont rejetées,
les styles inline et balises sémantiques courantes sont reconnus, les feuilles
CSS, scripts, liens actifs, pièces jointes et ressources externes sont ignorés.
Les fichiers locaux texte/Markdown/HTML/RTF sont limités à 8 Mio avant décodage :
`DocumentImportSource.read(_:)` ouvre sans blocage, refuse les fichiers non
ordinaires et borne aussi la lecture si le fichier grandit. Le collage
HTML/RTF est également borné à 8 Mio. Le menu compact « Mise en forme » propose
les quatre traits, des polices, tailles, couleurs, alignements, titres et listes.
Le collage dans l'éditeur et le collage global passent par NSTextView pour
conserver l'undo natif ; les changements d'attributs manuels enregistrent leur
inverse dans l'UndoManager propre au document. Les compositions IME ne sont
jamais remplacées par les mises à jour de l'interface.
Le collage est ignoré pendant une composition IME ; il ne passe jamais
par un importeur riche non filtré pendant cette composition.

Une chaîne attribuée ne contient aucun attribut sur une plage vide.
`finalParagraphAttributes(text:formatting:size:)` restitue donc les attributs
du dernier paragraphe vide séparément ; la capture les reçoit avec
`formatting(_:finalParagraphAttributes:)`. Sans ce paramètre, elle omet ce
paragraphe et ne lui attribue jamais le style du LF précédent.
`DocumentTextView` conserve ces attributs avec leur identité UTF-16, les installe
dans `typingAttributes` à l'initialisation et lorsque le curseur revient à la fin,
et conserve la valeur mémorisée lors des captures avec une sélection ailleurs.
Les commandes au curseur publient leur style sans attendre une saisie ; leurs
inverses et ceux des éditions de texte conservent aussi cet état séparé.
Les corrections appliquées par le modèle lui transmettent explicitement leur
mise en forme, y compris celle du paragraphe vide. Aucun caractère factice ni
attribut placé sur le LF précédent n'est utilisé. Le JSON et l'import DOCX
conservent ainsi les alignements, titres et listes/profondeurs de ce paragraphe.

## Limites et vérification

`DocumentFormatting.replacingAll(_:)` applique les corrections groupées dans
les coordonnées UTF-16 initiales. Sans changement de LF, texte et styles sont
remappés en un parcours ; les éditions de limites de paragraphe gardent le
comportement des remplacements successifs de droite à gauche. Les tests
`RichDocumentMutationTests` comparent texte et mise en forme, y compris aux
frontières d'accents décomposés, d'emoji et de paragraphes vides.

DOCX est borné à 500 000 caractères, 20 000 paragraphes et styles, 8 Mio de XML
principal et 100 000 éléments. L'export est déterministe à entrée identique,
utilise un fichier temporaire dans le dossier de destination, fsync puis
remplacement atomique ; un échec conserve le fichier existant. Les destinations
non ordinaires et les liens symboliques de fichier sont refusés.
La police Word est exprimée en demi-points ; les arrondis sont signalés.
Les polices absentes du Mac reçoivent un substitut local.

Les listes préservent type et profondeur, avec les marqueurs usuels. Les valeurs
de départ personnalisées, reprises/restarts complexes, puces personnalisées et
styles Word liés ne sont pas reproduits. Les titres et listes RTF sont restitués
par leurs attributs natifs ; le niveau sémantique d'un titre peut être perdu lors
d'un passage dans un autre logiciel RTF, tout en conservant son apparence.
L'HTML utilise des styles inline et des marqueurs de paragraphe Sillage pour
préserver exactement le texte, y compris ses sauts de ligne et blancs.
Le passage par une simple `NSAttributedString`, notamment les imports RTF/HTML
et le presse-papiers riche, ne transporte pas cet état séparé du paragraphe vide.
Un style distinct de fin peut donc être perdu par ces échanges externes ; cette
limite est distincte de la sauvegarde JSON et de l'édition native. L'export HTML
depuis le modèle peut écrire les propriétés du bloc vide, mais son import actuel
rend seulement une chaîne attribuée et ne les restitue pas séparément.

Tests ciblés : `test_document_import.py`, `test_document_export.py`,
`DocumentImportTests`, `DocumentStoreTests`, `RichDocumentTests`. Les tests
AppKit de `RichDocumentTests` et `NativeFormattingTests` sont conditionnels macOS ; les exécuter sur le Mac
cible, puis vérifier les dialogues, les raccourcis, le copier/coller, les listes,
le retour IME, l'undo/redo et les changements de document pendant un import.
Une annulation du client ne peut pas rappeler une écriture locale déjà en cours
dans le moteur ; celle-ci porte sur le texte capturé lors du clic Exporter.
Un résultat d'export arrivé après une édition ou un changement de document ne
modifie pas l'état ni le document actif.
L'édition du texte ou des styles et le changement de document annulent le suivi
de cet export et retirent son indicateur de progression ; le fichier capturé
peut toutefois être déjà en cours d'écriture dans le moteur.

La réponse d'import riche est aussi bornée à 15 Mio encodés pour laisser la
place à l'enveloppe JSONL de 16 Mio. Les styles malformés dans un JSON de
sauvegarde ne font pas perdre le texte sain du document : leur décodage est
facultatif et leur identité est vérifiée avant usage.
