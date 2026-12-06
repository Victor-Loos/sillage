# Client natif Sillage

- Application macOS 14+ exclusivement, SwiftUI/AppKit et NSTextView ; aucune
  substitution Electron, WebView ou interface web.
- Conserver le fonctionnement autonome local : `engine/sillage` est la seule
  source du moteur et est copié uniquement dans le bundle de distribution.
- L'API de reformulation reste un choix explicite ; aucun repli automatique ni
  envoi de texte en arrière-plan. Clés uniquement dans le Trousseau macOS.
- Préserver les plages UTF-16, la réactivité M1 16 Go et le chargement facultatif
  et éphémère du modèle génératif.
- Conserver le fleuron personnalisé depuis `resources/Branding/fleuron.json`,
  sans ajouter de logo à la barre supérieure.
- Le script d'assemblage vérifie les ressources préparées sans téléchargement,
  matérialise les liens externes et ne copie pas les adaptateurs HTTP/MCP/web.
- Vérifier les scripts avec `python3 -m unittest discover -s apps/macos/tests -v`.
  Vérifier le cœur avec `swift test --package-path apps/macos` si Swift disponible.
  La compilation de l'interface et sa recette exigent Mac ; ne pas les annoncer
  vérifiées depuis Linux.
