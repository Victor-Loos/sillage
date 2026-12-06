# Interface web

## Réviser dans le texte

La rédaction utilise un champ texte natif du navigateur. « Analyser le texte »
(Ctrl/⌘ + Entrée) lance explicitement la vérification, puis ouvre l'onglet Rédaction.
Les passages à examiner y sont surlignés : langue en rose, typographie en bleu,
style en jaune. Cliquer sur un passage ou l'activer au clavier ouvre ses
suggestions dans le panneau de relecture. Plusieurs détections peuvent porter sur
le même passage ; elles restent sélectionnables séparément.

Les filtres réduisent à la fois les annotations visibles et la liste des
passages. Les flèches du panneau et Alt + flèche haut/bas parcourent les détections.
Le texte original est conservé exactement, y compris les emoji, retours de ligne
et accents décomposés. Les indicateurs d'insertion ne font pas partie du texte.

Une suggestion n'est appliquée qu'après votre clic. Le serveur vérifie la version
source, effectue la correction et retourne une nouvelle analyse. Le panneau passe
au prochain passage à examiner. « Écrire » ou « Modifier moi-même » retrouve le
texte éditable. Toute modification ou changement d'options invalide les anciennes
annotations ; une nouvelle analyse est nécessaire. Aucun texte n'est envoyé
pendant la frappe ou lors de la restauration d'un brouillon.

Sur téléphone, le détail est affiché sous le texte et un bouton permet de revenir
au passage. Les espaces de travail restent accessibles dans la navigation haute.

## Consulter

Le dictionnaire sépare la liste des notices et la lecture de la notice sélectionnée.
Les mots liés permettent de poursuivre une consultation sans quitter cet espace.
Les conjugaisons se lisent par mode et temps. Les guides proposent un catalogue
filtrable par rubrique et sujet, puis un article unique dans la zone de lecture.
« Lire le guide » depuis une détection mène directement à l'article associé.
Le brouillon reste disponible en revenant à Rédaction.

## Historique local

L'historique utilise `localStorage` sur l'origine du site, jamais le serveur.
Le brouillon est enregistré après une courte pause de frappe et à la fermeture
ou au changement d'onglet. Une version est conservée lors de la révision et des
corrections ; la restauration préserve aussi le brouillon qu'elle remplace.
Les résultats moteur et le jeton Bearer ne sont jamais persistés.

Jusqu'à 20 textes et 10 versions par texte sont conservés. Un budget global de
1,5 million de caractères JSON borne la place utilisée. Les versions anciennes,
puis les textes les moins récents, peuvent être retirés ; un message l'annonce.
Aucun texte conservé n'est tronqué. Si l'enregistrement est impossible (quota,
stockage interdit ou brouillon hors budget), le texte courant reste dans l'onglet
et un message invite à l'exporter.

Désactiver l'enregistrement suspend les nouvelles sauvegardes ; les archives
antérieures ne sont pas effacées. « Effacer l'historique » les supprime, conserve
le texte ouvert uniquement en mémoire et active le mode privé pour éviter de le
réenregistrer immédiatement. Supprimer les données du site depuis le navigateur
supprime aussi l'historique. Il n'existe pas de sauvegarde distante ni de
synchronisation entre appareils ; exporter les textes importants.

Si un autre onglet modifie ou efface l'historique, l'enregistrement de cet onglet
est suspendu pour éviter d'écraser des données plus récentes ou de réenregistrer
des textes supprimés. Le brouillon reste en mémoire ; exportez-le avant de
recharger pour retrouver l'état commun de l'historique.

Une suppression n'est annoncée réussie qu'après confirmation du stockage. Si le
navigateur la refuse, le texte reste accessible pour réessayer ou l'exporter et
le message d'erreur reste visible. Si le choix du mode privé ne peut pas être
persisté, l'interface précise qu'il ne vaut que pour l'onglet courant.
