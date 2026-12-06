# Migration vers le dépôt unique

Les sources actives sont réunies dans le dépôt Sillage :

- `engine/sillage` et `engine/vendor` : moteur commun, une seule source ;
- `apps/server` : interface réseau et web ;
- `apps/macos` : application native et tests Swift ;
- `resources` : guides, branding, licences et manifests communs.

Le dépôt part d'un commit initial unique, réuni à partir des sources séparées ;
l'historique antérieur n'a pas été repris. Aucun dépôt GitHub n'a été créé ni poussé
automatiquement. Aucun `.git` imbriqué n'est nécessaire dans les applications.

L'ancien dossier natif, devenu un lien de confort vers `apps/macos`, reste
extérieur au dépôt et ne fait pas partie de la publication. Sa copie de travail
antérieure, avec son historique Git et ses modifications non reportées, a été
archivée hors du dépôt, dans le répertoire de sauvegarde de la migration. Cette
archive n'est pas une source active ; elle est conservée par prudence.

Les corpus, modèles, runtimes et caches préparés n'ont pas été dupliqués. Ils
restent dans le répertoire externe `sillage-data`, dont l'emplacement est
configurable. Les anciens liens absolus du checkout ont été retirés. Les caches
de travail historiques sont conservés à l'extérieur du dépôt ; une construction
ne doit pas les exiger.

Une copie isolée des fichiers destinés à Git a été vérifiée sans les données
préparées de la machine. Les tests et la compilation réelle de l'interface Swift
sur macOS restent distincts des tests d'assemblage exécutables sous Linux.
