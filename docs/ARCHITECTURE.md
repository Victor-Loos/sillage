# Un moteur, deux applications

`engine/sillage` contient la correction, les dictionnaires, les guides et les
opérations locales communes. Le moteur utilise la bibliothèque standard Python
et le Grammalecte épinglé dans `engine/vendor`. Il ne dépend pas de FastAPI, MCP
ou Swift. Les ressources textuelles, les licences et les manifests sont dans
`resources/`.

Le paquet `sillage_server`, dans `apps/server`, importe ce moteur et ajoute la
validation des requêtes réseau, l'application contrôlée des suggestions, HTTP,
MCP et les fichiers de la web UI. Le paquet Python construit à la racine contient
les deux namespaces, mais il n'existe qu'une source du moteur. La wheel embarque
les guides et Grammalecte, jamais les bases SQLite ou les modèles.

L'application Swift dans `apps/macos` utilise le protocole JSONL du moteur local.
Pendant l'assemblage macOS, le moteur commun est copié dans le bundle avec ses
ressources. Cette copie est un artefact de construction, pas une deuxième source
à maintenir. Les dépendances serveur et la web UI ne sont pas embarquées.
Le bundle conserve un layout interne `backend/` et `Resources/` pour son runtime ;
ces noms internes ne représentent pas des répertoires de développement du dépôt.

Le serveur et le client natif ne partagent ni les documents de l'utilisateur ni
les jetons. La web UI conserve son historique dans le navigateur. Le client natif
conserve les documents localement et les clés de reformulation dans le Trousseau.
La reformulation par API reste une option explicite du client natif ; elle ne
fait pas partie des outils réseau du serveur.

Les corpus, poids et runtimes sont préparés hors du dépôt. Les chemins source,
wheel et bundle sont résolus par `engine/sillage/paths.py`. Le serveur se construit
sans modèle génératif et fonctionne sans corpus pour la correction et les guides.
L'application native reste indépendante de tout service réseau.

Les versions peuvent être publiées séparément. Une évolution du protocole JSONL
doit être testée avec le client Swift ; une évolution HTTP/MCP doit être testée
avec ses clients de protocole. Les modifications linguistiques passent par les
tests communs avant toute publication d'une application.

## Documentation de référence

- [PUBLISHING.md](PUBLISHING.md) : contrôles à passer avant la publication du dépôt.
- [PRESERVATION.md](PRESERVATION.md) : origine des sources réunies et sort des archives de migration.
- [VALIDATION.md](VALIDATION.md) : rapport de validation du dépôt réuni.
- [../apps/macos/docs/DESIGN.md](../apps/macos/docs/DESIGN.md) : direction de l'interface native.
