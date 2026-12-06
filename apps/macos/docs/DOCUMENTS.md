# Documents locaux

L’ouverture native propose texte UTF-8, Markdown, RTF, HTML et DOCX. Le document
importé rejoint l’historique local ; le fichier source reste intact. Les styles
pris en charge sont conservés dans l’éditeur, les sauvegardes et les formats
enrichis. Le contrat précis figure dans [RICH-DOCUMENTS.md](RICH-DOCUMENTS.md).

## Ouverture

Les lectures locales sont bornées avant décodage ; seuls les fichiers ordinaires
sont acceptés, afin qu’un périphérique ou FIFO ne bloque pas le lecteur. Le
HTML est analysé sans WebKit ni chargement de ressources externes. Le RTF est
assaini pour ne retenir que le sous-ensemble d’attributs connu de Sillage.

DOCX utilise `EngineClient.importDocument(path:)`, opération JSONL
`import_document`, paramètres `{path:String}`. `DocumentImportResult` contient
`text`, `format`, `warnings` et `formatting` facultatif. Le moteur utilise
`zipfile` et l’analyseur XML standard : aucune extraction de fichier ni
exécution de macro, aucun accès aux URL et objets incorporés. Les DTD et entités
sont refusées, y compris en XML UTF-16. Archives chiffrées, corrompues, ambiguës
ou dépourvues de corps Word valide sont refusées.

Paragraphes, tabulations et Unicode restent représentés dans le texte. Les
cellules deviennent du texte séparé par tabulations, les lignes de tableaux
par sauts de ligne. Les suppressions suivies et déplacements sortants sont
ignorés ; les insertions deviennent du texte ordinaire. Les marques de
paragraphes supprimées joignent les paragraphes. Les styles hérités pris en
charge et leurs désactivations explicites sont résolus sans importer tout le
modèle de mise en page Word.

Les erreurs de lecture portent `DOCUMENT_IMPORT_FAILED`, les paramètres
invalides `INVALID_PARAMS`. Les limites sont notamment un fichier de 32 Mio,
2 048 membres ZIP, 128 Mio décompressés déclarés, XML borné et 500 000 caractères
de texte ; aucune troncature silencieuse. Notes, commentaires, médias,
en-têtes/pieds de page et fonctions non conservées donnent des avertissements.
Les anciens `.doc` et `.docm` ne sont pas pris en charge.

L’import est asynchrone. Nouvelle ouverture, modification du texte ou du titre,
changement de document et fermeture invalident la tâche ; ni résultat tardif
ni erreur périmée ne remplacent l’état courant.

## Styles et export

Gras, italique, soulignement, barré, police, taille, couleur, alignement, titres
1–6 et listes simples sont persistants. Les plages sont validées en UTF-16
contre la version exacte du texte. Les décorations du correcteur restent
temporaires et ne sont jamais enregistrées comme des styles de document.
Le presse-papiers utilise les commandes natives explicites ; le formatage
et l’édition participent à l’annulation de NSTextView.

Le panneau Enregistrer offre **TXT, Markdown, RTF, HTML et DOCX**. Suffixe et
filtre suivent le choix ; l’écriture est atomique. TXT et Markdown restituent
le texte UTF-8, sans conversion automatique de styles en balisage Markdown.
RTF et HTML préservent le sous-ensemble de styles connu. Les contenus et valeurs
de styles sont échappés, sans ressource distante ; les retours de ligne initiaux
et les caractères combinés/emoji sont conservés.

DOCX passe par `EngineClient.exportDocument(path:text:formatting:)` et
`export_document`. Le JSON encodé est borné avant le lancement du moteur ;
l’erreur suggère un extrait ou un autre format si nécessaire. Le ZIP Word
produit est déterministe, l’écriture temporaire remplacée atomiquement après
succès. Voir [RICH-DOCUMENTS.md](RICH-DOCUMENTS.md) pour les schémas et les
limites de fidélité : pagination, médias, notes, tableaux éditables et
numérotations complexes ne sont pas reproduits.

## Vérification native

Les tests Python et Swift couvrent les archives hostiles, les bornes, Unicode,
les styles hérités, les sauvegardes et un trajet JSONL réel export/import.
Les tests AppKit conditionnels doivent être exécutés sur Mac pour la lecture
RTF/HTML, le copier-coller, l’IME, l’annulation et les panneaux natifs.
Une analyse syntaxique Swift sous Linux ne remplace pas ces vérifications.
