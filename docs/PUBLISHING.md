# Publier le dépôt

Le dépôt Git à publier est la racine de Sillage, contenant `engine/`, `apps/`,
`resources/`, `tools/`, `tests/` et `docs/`. Ne pas initialiser de dépôts Git dans
les applications. Le dépôt part d'un commit initial unique, sans historique
repris : les sources du client natif et les corrections importées des copies
antérieures y sont comprises.

## Avant le premier push

```sh
python3 tools/check-publication.py
git diff --check
git status --short
```

Le contrôle inspecte les fichiers suivis et les nouveaux fichiers non ignorés,
sans les ajouter à l'index. Il refuse les liens externes/absolus, données préparées,
runtimes, environnements locaux et gros fichiers. Les exclusions `.gitignore`
ne retirent pas un fichier déjà suivi : examiner aussi le diff final.
Les archives de migration à l'extérieur du dépôt ne font pas partie de la publication.

Exécuter ensuite les vérifications décrites dans README.md et contrôler un clone
ou une copie isolée sans le répertoire `sillage-data`. La correction, les guides,
le transport HTTP/MCP et les assets web doivent fonctionner sans dépendre des
préparations locales. La compilation du client macOS exige un Mac ; la CI fournit
un job macOS pour les tests Swift et la compilation release.

Le dépôt distant n'est pas créé automatiquement par cette migration. Une fois le
nom du dépôt GitHub choisi et le compte connecté, ajouter le remote, créer le
commit de migration puis pousser normalement. Aucun push miroir ni réécriture
d'historique n'est nécessaire pour cette réorganisation.

## Versions indépendantes

Un dépôt unique n'impose pas une publication simultanée des deux applications.
Des tags distincts comme `server-v1.0.0` et `macos-v1.0.0` peuvent identifier leurs
versions. Les artefacts générés ne sont pas committés : wheel/image pour le
serveur, bundle signé/notarisé pour macOS selon le canal de distribution.

Les corpus et modèles restent hors Git. Conserver leurs sources et licences dans
les manifests, puis choisir une distribution adaptée à leur taille et à leurs
conditions de redistribution. Le modèle génératif n'est pas requis pour utiliser
le serveur de correction.
