#if os(macOS)
import Foundation
import SwiftUI
import SillageCore

@MainActor
struct RemotePreferencesView: View {
    @ObservedObject var model: WorkspaceModel
    // This draft never enters WorkspaceModel or preferences. Existing keys are
    // checked with contains(account:), never loaded into the SecureField.
    @State private var newAPIKey = ""
    @State private var hasStoredKey: Bool?
    @State private var keychainMessage: String?
    @State private var keychainFailed = false

    var body: some View {
        Form {
            Section("Fournisseur de reformulation") {
                Picker("Reformuler avec", selection: $model.rewriteProvider) {
                    ForEach(RewriteProvider.allCases) { provider in
                        Text(provider.label).tag(provider)
                    }
                }
                .pickerStyle(.radioGroup)

                Text("Le mode local est utilisé par défaut. Le texte à reformuler est envoyé au serveur indiqué uniquement si vous sélectionnez « API compatible OpenAI », puis cliquez sur « Reformuler ».")
                    .font(.caption).foregroundStyle(.secondary)
                Text("La correction, les dictionnaires et les guides restent sur votre Mac. Aucun basculement vers l’API ni nouvel essai n’est automatique.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section("Serveur compatible OpenAI") {
                TextField("URL de base", text: $model.apiConfiguration.baseURL,
                          prompt: Text("https://api.openai.com/v1"))
                    .autocorrectionDisabled()
                Text("Utilisez l’adresse fournie pour l’API, avec son préfixe éventuel /v1. HTTPS est obligatoire, sauf sur localhost, 127.0.0.1 ou ::1. Ne placez aucune clé dans l’URL.")
                    .font(.caption).foregroundStyle(.secondary)
                TextField("Identifiant du modèle", text: $model.apiConfiguration.model,
                          prompt: Text("ID exact fourni par le serveur"))
                    .autocorrectionDisabled()

                LabeledContent("Limite de sortie (tokens)") {
                    TextField("128 à 32 768", value: $model.apiConfiguration.maximumTokens,
                              format: .number.grouping(.never))
                        .multilineTextAlignment(.trailing)
                        .frame(width: 120)
                }
                Picker("Compatibilité des tokens", selection: $model.apiConfiguration.tokenParameter) {
                    ForEach(CompletionTokenParameter.allCases, id: \.self) { parameter in
                        Text("\(parameter.label) (\(parameter.rawValue))").tag(parameter)
                    }
                }
                Text("Choisissez « Serveur historique » seulement si votre serveur demande max_tokens. La limite inclut les tokens de raisonnement avec max_completion_tokens ; elle ne garantit pas la longueur du texte visible.")
                    .font(.caption).foregroundStyle(.secondary)

                Toggle("Définir une température", isOn: temperatureEnabled)
                if model.apiConfiguration.temperature != nil {
                    LabeledContent("Température (0 à 2)") {
                        TextField("Température", value: temperature,
                                  format: .number.precision(.fractionLength(0...2)))
                            .multilineTextAlignment(.trailing)
                            .frame(width: 120)
                    }
                }
                Text("Sans température explicite, le paramètre est omis pour laisser le modèle utiliser son réglage par défaut. Certains modèles refusent ce paramètre.")
                    .font(.caption).foregroundStyle(.secondary)

                if let configurationError {
                    Label(configurationError, systemImage: "exclamationmark.circle")
                        .font(.caption).foregroundStyle(.red)
                }
            }

            Section("Clé API dans le Trousseau macOS") {
                SecureField("Nouvelle clé API", text: $newAPIKey,
                            prompt: Text("Saisir uniquement pour ajouter ou remplacer une clé"))
                    .onSubmit { saveKey() }
                if let hasStoredKey {
                    Label(hasStoredKey ? "Une clé est enregistrée pour cette adresse." : "Aucune clé enregistrée pour cette adresse.",
                          systemImage: hasStoredKey ? "checkmark.shield" : "key")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Text("Une clé existante n’est jamais affichée dans ce champ. Enregistrer remplace la clé de cette adresse ; changer l’adresse efface la saisie en cours et utilise une entrée distincte du Trousseau. Un serveur sans authentification peut fonctionner sans clé.")
                    .font(.caption).foregroundStyle(.secondary)
                HStack {
                    Button("Enregistrer dans le Trousseau") { saveKey() }
                        .disabled(newAPIKey.isEmpty || configurationError != nil)
                    Button("Supprimer du Trousseau", role: .destructive) { deleteKey() }
                        .disabled(hasStoredKey == false || model.apiConfiguration.credentialAccount.isEmpty)
                }
                if let keychainMessage {
                    Text(keychainMessage)
                        .font(.caption)
                        .foregroundStyle(keychainFailed ? Color.red : Color.secondary)
                        .accessibilityLabel(keychainMessage)
                }
                Text("Ces réglages et les boutons du Trousseau ne contactent pas le serveur. La clé n’est enregistrée ni dans les préférences, ni dans les documents, ni dans le moteur Python.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .onAppear { refreshKeyPresence() }
        .onChange(of: model.apiConfiguration.baseURL) { _, _ in
            newAPIKey = ""
            keychainMessage = nil
            refreshKeyPresence()
        }
        .onDisappear { newAPIKey = "" }
    }

    private var temperatureEnabled: Binding<Bool> {
        Binding(get: { model.apiConfiguration.temperature != nil }, set: { enabled in
            model.apiConfiguration.temperature = enabled ? (model.apiConfiguration.temperature ?? 0.7) : nil
        })
    }

    private var temperature: Binding<Double> {
        Binding(get: { model.apiConfiguration.temperature ?? 0.7 }, set: {
            model.apiConfiguration.temperature = $0
        })
    }

    private var configurationError: String? {
        do { _ = try model.apiConfiguration.endpoint(); return nil }
        catch { return error.localizedDescription }
    }

    private func refreshKeyPresence() {
        do {
            hasStoredKey = try APIKeychain.contains(account: model.apiConfiguration.credentialAccount)
        } catch {
            hasStoredKey = nil
            showKeychainError(error)
        }
    }

    private func saveKey() {
        guard !newAPIKey.isEmpty else { return }
        do {
            _ = try model.apiConfiguration.endpoint()
            guard !newAPIKey.unicodeScalars.contains(where: {
                CharacterSet.controlCharacters.contains($0) || CharacterSet.whitespacesAndNewlines.contains($0)
            }) else {
                throw RemoteRewriteError.configuration("La clé API contient un espace ou un caractère de contrôle. Corrigez la saisie avant de l’enregistrer.")
            }
            try APIKeychain.save(newAPIKey, account: model.apiConfiguration.credentialAccount)
            newAPIKey = ""
            hasStoredKey = true
            keychainFailed = false
            keychainMessage = "Clé enregistrée dans le Trousseau pour cette adresse."
        } catch { showKeychainError(error) }
    }

    private func deleteKey() {
        do {
            try APIKeychain.delete(account: model.apiConfiguration.credentialAccount)
            newAPIKey = ""
            hasStoredKey = false
            keychainFailed = false
            keychainMessage = "Clé supprimée du Trousseau pour cette adresse."
        } catch { showKeychainError(error) }
    }

    private func showKeychainError(_ error: Error) {
        keychainFailed = true
        keychainMessage = error.localizedDescription
    }
}
#endif
