# Couverture des applications

Les deux applications partagent le moteur, pas leur interface ni leur stockage
de documents. L'application macOS reste autonome et locale.

| Fonction | Moteur commun | macOS | Serveur et web |
| --- | --- | --- | --- |
| Orthographe, grammaire, typographie | Grammalecte 2.3.0 et règles Sillage | Oui, local | Oui, local au serveur |
| Graphie traditionnelle/1990 | Dictionnaires sélectionnables | Oui | Oui, options par requête |
| Style, répétitions et statistiques | Repères explicables, sans certitude sémantique | Oui | Oui |
| Dictionnaires et conjugaisons | Corpus SQLite facultatif, sources préservées | Oui | Oui |
| Guides originaux | 78 articles embarqués | Oui | Oui |
| Corrections sélectionnées | Plages UTF-16 | Éditeur NSTextView | API contrôlée et annotations web cliquables |
| Correction autonome par politique | Suggestions du moteur | Relecture manuelle | Liste explicite de règles, 1–3 passages |
| Documents et historique | Aucun stockage commun | Documents locaux, texte enrichi, formats de bureau | Texte brut, historique local au navigateur |
| Syntaxe approfondie | spaCy local facultatif | Profils préparés | Pas d'endpoint public |
| Sens et reformulation locale | Runtime llama.cpp facultatif | Oui, après action utilisateur | Pas d'endpoint public ; le LLM appelant rédige |
| Reformulation par API externe | Absente du moteur commun | Fournisseur explicite, clé au Trousseau | Aucune API de modèle appelée |
| Intégration assistant | JSONL interne | Client local du moteur | MCP STDIO et Streamable HTTP, API HTTP |

Les scores et le nombre de détections ne certifient pas la qualité ou la fidélité
d'un texte. Les remarques de style ne constituent pas nécessairement des fautes.
Les données absentes des articles lexicaux restent absentes. Voir les détails
[serveur](../apps/server/README.md), [macOS](../apps/macos/README.md),
[lexique](LEXICON.md) et [protocole moteur](ENGINE-PROTOCOL.md).
