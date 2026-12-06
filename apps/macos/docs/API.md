# Reformulation via une API compatible OpenAI

La reformulation locale reste le choix par défaut. Le fournisseur API est une
option explicite pour utiliser un modèle accessible sur un serveur choisi par
l’utilisateur. La correction, les dictionnaires et les guides restent locaux
dans les deux modes.

Le panneau `RemotePreferencesView(model:)` permet de préparer les réglages sans
connexion au serveur. Le texte à reformuler ne doit être transmis qu’après
sélection du mode **API compatible OpenAI**, puis clic sur **Reformuler**. Le
client ne bascule pas entre fournisseurs et ne relance pas une requête après
une erreur. Une panne du moteur local ne déclenche jamais un appel distant.

## Réglages

- **URL de base** : adresse de l’API avec son préfixe, par exemple
  `https://api.openai.com/v1`. Le client ajoute `/chat/completions` ; une URL
  terminée exactement par ce chemin est aussi acceptée. Il n’ajoute pas `/v1`
  automatiquement. Une barre finale est acceptée.
- **Identifiant du modèle** : ID exact communiqué par le serveur. Aucun modèle
  n’est présélectionné, découvert ou téléchargé automatiquement.
- **Limite de sortie** : de 128 à 32 768 tokens, 4 096 par défaut. Le serveur peut
  imposer une limite différente ; cette borne n’est pas une estimation de coût.
- **Compatibilité** : `max_completion_tokens` par défaut ; `max_tokens` seulement
  pour les serveurs historiques qui l’exigent. Un seul de ces champs est envoyé.
- **Température** : absente par défaut. L’option permet de définir une valeur
  entre 0 et 2 ; la désactivation retire le champ de la requête. Certains modèles
  ne l’acceptent pas.

La référence officielle décrit `max_completion_tokens` comme une limite
incluant le raisonnement et déprécie `max_tokens`. Elle documente aussi les
messages, la température facultative et les raisons de fin de génération :
[Create chat completion, OpenAI API Reference](https://developers.openai.com/api/reference/resources/chat/subresources/completions/methods/create).
La compatibilité réelle dépend du modèle et du serveur choisis ; aucun essai
avec un fournisseur réel n’a été effectué dans cet environnement.

## Clés et destination

La clé est enregistrée uniquement dans le **Trousseau macOS**, par
`APIKeychain.save(_:account:)`. Le compte est
`apiConfiguration.credentialAccount` : l’URL de base, débarrassée des espaces
extérieurs et des barres finales. Le modèle et les paramètres de génération ne
changent pas ce compte. Une autre URL, même sur le même hôte, utilise une entrée
distincte ; les entrées anciennes peuvent être supprimées en rétablissant leur
URL dans les réglages.

Le `SecureField` contient seulement une nouvelle saisie. L’existence d’une clé
est vérifiée par `contains(account:)`, sans la charger dans le champ. La saisie
est effacée après enregistrement ou suppression, au changement d’URL et à la
fermeture du panneau. Enregistrer remplace la clé de l’adresse actuelle ;
supprimer agit uniquement sur cette entrée. Les espaces et caractères de
contrôle sont refusés. Un serveur sans authentification peut être utilisé sans
clé ; aucun en-tête `Authorization` n’est alors envoyé.

La clé ne doit jamais passer par `UserDefaults`, les fichiers des documents, les
journaux ou le protocole du moteur Python. Elle ne doit pas être placée dans
l’URL. Le client refuse les URL avec identifiant, mot de passe, requête ou
fragment. HTTPS est exigé, avec la vérification TLS normale du système. HTTP
n’est autorisé que pour `localhost`, `127.0.0.1` et `::1`, avec un port valide.

Toutes les redirections HTTP sont refusées, y compris vers le même hôte. Ni le
texte ni la clé ne sont renvoyés vers une destination indiquée par une réponse
de redirection. Les sessions sont éphémères : ni cache applicatif, ni cookies,
ni identifiants HTTP enregistrés ne sont réutilisés. La politique de traitement
des textes chez le serveur choisi reste celle de ce serveur ; le mode API
n’offre pas les garanties de conservation locale du mode sur ce Mac.

## Requête et réponse

L’appel Swift effectue un `POST` JSON sur le point d’accès configuré. Il envoie
l’ID du modèle, une consigne de révision en français, le texte soumis, la limite
de tokens, `stream: false` et, si choisie, la température. Il ne joint ni
historique des documents, ni dictionnaire personnel, ni clé dans le JSON. La clé
est utilisée uniquement dans l’en-tête `Authorization: Bearer …` du serveur
configuré.

Les intentions acceptées sont `clarity`, `shorter`, `formal`, `inclusive`,
`polish` et `moderate`.
L’entrée doit être non vide et comporter au plus 12 000 scalaires Unicode, comme
la limite du moteur Python local. Un emoji composé peut compter pour plusieurs
scalaires ; cette limite est indépendante des offsets UTF-16 de l’éditeur.

Une réponse n’est acceptée qu’avec `finish_reason: "stop"`, sans appel d’outil
ni fonction. Le contenu doit être une chaîne non vide ou une liste entièrement
composée de parties `{ "type": "text", "text": "…" }`. Le client refuse les
sorties vides, les blocs `<think>`, le JSON mal formé et les parties inconnues
plutôt que d’en afficher un extrait. `length` produit une erreur de troncature ;
`content_filter` et un champ `refusal` non vide produisent un refus générique.

La réception est bornée à 2 Mio, y compris sans `Content-Length`. Un dépassement
interrompt la tâche réseau avant d’accumuler la suite du corps. Le délai est de
180 secondes par défaut. L’annulation de la tâche Swift interrompt la session
HTTP et remonte une `CancellationError`, sans nouvel essai. Une nouvelle action
explicite peut ensuite lancer une nouvelle requête.

Les erreurs HTTP affichent le code et, pour certains statuts, une aide locale
(clé, URL, modèle, quota ou paramètres à vérifier). Les corps d’erreur et de
refus fournis par le serveur ne sont jamais repris : ils peuvent citer une clé,
un fragment de clé ou le texte source. Les erreurs réseau sont converties en
codes et messages locaux sans URL ni `userInfo` de Foundation.

## Raccordement à l’application

Types publics de `SillageCore` :

```swift
RewriteProvider.local
RewriteProvider.compatibleAPI

APIConfiguration(
    baseURL: String, model: String, maximumTokens: Int,
    tokenParameter: CompletionTokenParameter, temperature: Double?
)
// CompletionTokenParameter.maxCompletionTokens / .maxTokens
// endpoint() throws -> URL ; credentialAccount: String

OpenAICompatibleClient(timeout: TimeInterval = 180)
// rewrite(text: String, mode: String, configuration: APIConfiguration,
//         apiKey: String) async throws -> RewriteResult
```

`WorkspaceModel` expose `@Published var rewriteProvider: RewriteProvider` et
`@Published var apiConfiguration: APIConfiguration`. Le parent doit les persister
sans secret, avec `.local` comme valeur initiale, et insérer
`RemotePreferencesView(model: model)` dans les réglages. Les modifications de
ces valeurs ne doivent déclencher aucun appel réseau.

Au clic sur Reformuler, le routage lit un instantané du fournisseur et de la
configuration. En mode API seulement, il charge la clé via
`APIKeychain.load(account: configuration.credentialAccount) ?? ""`, puis appelle
le client Swift directement. Aucun modèle GGUF ni moteur Python n’est requis
pour cette branche. En mode local, le routage conserve l’appel au moteur local.
Une erreur reste dans le fournisseur choisi.

Le parent conserve la tâche pour l’annuler lors d’une modification du texte,
du document ou des paramètres de reformulation, et à la fermeture. Il ignore
tout résultat devenu obsolète et présente la proposition à côté de l’original,
avec application seulement sur demande. `RewriteResult.local` vaut `false`
pour les réponses API. `RemoteRewriteError` expose les cas `configuration`,
`invalidInput`, `http`, `transport`, `invalidResponse`, `oversizedResponse`,
`truncated` et `refusal` ; `CancellationError` doit rester silencieuse dans l’UI.

## Validation

`RemoteRewriteClientTests` utilise de vrais échanges HTTP sur deux serveurs
fixture loopback, sans contacter un fournisseur. Les jetons de test sont
synthétiques ; aucune clé réelle n’est nécessaire. Python sert uniquement cette
fixture de tests, pas le transport de l’application.

Les tests couvrent le JSON sortant, les paramètres courant et historique,
l’absence de température par défaut, les URL et entrées interdites, les erreurs
expurgées, les redirections de même origine et vers un autre port, les réponses
partielles, les tailles annoncées et non annoncées, les cookies, le délai et
l’annulation suivie d’un nouvel appel explicite.

Sous Linux, les tests du cœur et la compilation stricte Swift 6 sont possibles.
Une analyse syntaxique du panneau ne vérifie ni ses types SwiftUI ni le
Trousseau. La compilation, les interactions natives et le parcours du Trousseau
restent à vérifier sur macOS 14 ou ultérieur.
