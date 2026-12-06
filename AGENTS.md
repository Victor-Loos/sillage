# Sillage : un dépôt, deux applications

Deux applications utilisent le même moteur : `engine/sillage` (Python standard),
`apps/server/sillage_server` (HTTP, MCP, web) et `apps/macos` (SwiftUI/AppKit,
macOS 14+). Ne pas recopier le moteur dans une application : seule la construction
finale embarque ses ressources. Les copies externes antérieures sont des archives,
pas des sources de développement actives.

- Lire README.md et docs/FEATURES.md avant de changer un contrat.
- Les plages partagées sont en UTF-16 ; les citations citent le texte inchangé.
  stdout du moteur JSONL et du transport MCP STDIO reste réservé au protocole ;
  logs sur stderr, sans textes ni jetons ; aucune clé API dans le moteur Python.
- Moteur, dictionnaires et guides locaux ; aucun téléchargement au lancement.
- Le serveur n'appelle pas de LLM externe. L'application native autorise une API
  de reformulation seulement après choix explicite du fournisseur et action de
  l'utilisateur ; clés exclusivement dans le Trousseau macOS.
- macOS cible : Apple M1 16 Go ; charger les modèles génératifs uniquement pendant
  les opérations demandées. L'application native reste autonome, sans serveur réseau.
- Ressources petites/versionnées dans `resources/`, corpus, poids et runtimes
  dans un répertoire externe configuré par SILLAGE_DATA_HOME/SILLAGE_DATA_DIR.
  Aucun chemin absolu de cette machine ni lien vers des données dans Git.
- Respecter sources, licences et données absentes ; pas de contenu inventé.
- Serveur : options propres à chaque requête, verrou Grammalecte, SQLite par
  opération ; aucune opération réseau exposant chemins locaux ou exécutables.
- Conserver le fleuron personnalisé dans resources/Branding/fleuron.json ; pas
  de logo ajouté dans la barre supérieure du client natif.
- Vérifier `python3 -m unittest discover -s engine/tests -v`,
  `python3 -m pytest tests/server -q`, `node --test tests/web/*.test.mjs`,
  `swift test --package-path apps/macos` si Swift disponible.
- Sur Mac : `swift build --package-path apps/macos -c release`, puis
  `apps/macos/tools/build-macos.sh`. Linux ne valide pas l'interface macOS.
- Répartir explicitement les fichiers entre agents ; ne pas écraser leur travail.
