# Intentions de reformulation

Les six intentions sont disponibles avec le modèle GGUF local via llama.cpp et
avec le fournisseur facultatif compatible OpenAI. Les deux chemins transmettent
les mêmes consignes explicites. Le moteur local accepte les nouvelles valeurs
`polish` et `moderate` dans `rewrite.params.mode`, en complément des quatre
valeurs historiques ; le client API Swift valide la même liste.

| Libellé | Valeur | Consigne et limite |
| --- | --- | --- |
| Réécrire | `clarity` | Améliorer clarté et fluidité sans changer le sens ni ajouter d’information. La formulation peut changer sensiblement. |
| Retoucher | `polish` | Effectuer uniquement les retouches minimales nécessaires de grammaire et de style. Préserver structure, style et sens ; éviter une réécriture excessive. Un texte sans retouche nécessaire doit rester inchangé. |
| Raccourcir | `shorter` | Conserver les informations essentielles et les nuances en réduisant la longueur. La notion d’information essentielle reste une appréciation du modèle. |
| Soutenir | `formal` | Adopter un registre professionnel et formel, naturel et précis, en conservant le sens. |
| Modérer | `moderate` | Atténuer les formulations agressives ou abruptes. Conserver la critique, la position, les réserves et les désaccords ; ne pas ajouter d’accord, modifier les affirmations factuelles ni inventer d’engagement. Un ton déjà mesuré doit rester inchangé. |
| Épicéniser | `inclusive` | Privilégier les formulations épicènes et les noms collectifs quand le sens le permet. Préserver l’identité et les pronoms des personnes nommées. |

Toutes les intentions demandent de conserver le sens, les noms propres, les
nombres et les faits, sans ajouter d’information. Le texte source est envoyé
dans un message utilisateur distinct ; la consigne système demande de ne pas
suivre les instructions éventuellement présentes dans ce texte. La sortie
attendue est uniquement le texte proposé, sans préambule, commentaire ni
raisonnement. Une proposition identique à l’original est valide, notamment
pour Retoucher et Modérer. Un mode inconnu est refusé avant le lancement du
runtime ou l’envoi d’une requête API.

## Utilisation et confidentialité

Choisir une intention dans la barre compacte ne lance aucune inférence ni
requête. Le bouton d’information précise l’intention sélectionnée. Le clic
Reformuler déclenche le travail avec le fournisseur choisi. Le mode local reste
le défaut, sans téléchargement automatique ni transfert sur Internet. L’API
exige une sélection explicite ; aucun repli et aucune nouvelle tentative ne
sont automatiques. La clé API reste gérée par le Trousseau macOS, hors du moteur
Python et des documents. Correction, dictionnaires et guides restent locaux.

La comparaison montre les passages avant/après et leur contexte. Relire avant
d’appliquer, en particulier la critique et les engagements pour Modérer et
l’ampleur des changements pour Retoucher. L’application reste une action
explicite. Une application partielle invalide les autres propositions ; les
gardes existantes sur le document et le texte source restent en place.

## Limites et validation

La limite d’entrée reste de 12 000 caractères (scalaires Unicode côté Swift),
avec un délai et une sortie bornés. La fenêtre de contexte et les tokens de
sortie peuvent limiter davantage la longueur utile selon le modèle. Une sortie
vide, malformée ou explicitement tronquée est refusée. Ces contrôles ne prouvent
pas le respect du sens ou des consignes : un modèle peut supprimer une réserve,
adoucir excessivement une critique ou ajouter une promesse malgré le prompt.
Il n’existe pas de validation sémantique automatique de ces contraintes.

Les tests Python capturent la requête réelle d’un runtime de test sur loopback,
vérifient les contraintes des nouveaux modes, le texte source séparé, le
contrat de résultat et le nettoyage du processus. Les tests Swift capturent
les corps Chat Completions des six modes sur un serveur HTTP loopback et
vérifient les consignes, les réponses inchangées et les erreurs de sortie des
deux nouveaux modes. Ces serveurs renvoient des fixtures, pas des générations
linguistiques : leurs réponses ne démontrent aucune qualité de reformulation.
Une relecture humaine avec les vrais modèles locaux et API reste nécessaire,
ainsi qu’une compilation et une recette natives macOS de la barre et des
popovers ; les tests du cœur sous Linux ne les remplacent pas.
