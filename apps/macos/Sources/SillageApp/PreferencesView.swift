#if os(macOS)
import AppKit
import SwiftUI

@MainActor
struct PreferencesView: View {
    @ObservedObject var model: WorkspaceModel
    @State private var newWord = ""
    var body: some View {
        TabView {
            Form {
                Section("Rédaction") {
                    Toggle("Privilégier l’orthographe rectifiée de 1990", isOn: $model.reform1990)
                    Toggle("Examiner le style et les répétitions", isOn: $model.checkStyle)
                    Toggle("Vérifier la typographie", isOn: $model.checkTypography)
                }
                Section("Lecture") {
                    HStack { Text("Taille du texte"); Slider(value: $model.editorSize, in: 14...28, step: 1); Text("\(Int(model.editorSize)) pt").monospacedDigit().frame(width: 44) }
                }
                Section("Moteur embarqué") {
                    LabeledContent("Correcteur", value: model.status?.engine.name ?? "Non démarré")
                    LabeledContent("Version", value: model.status?.engine.version ?? "-")
                    LabeledContent("Dictionnaires", value: "\(model.status?.lexicon.entries ?? 0) entrées")
                    Text("La correction, les dictionnaires et les guides restent locaux. La reformulation peut utiliser une API uniquement lorsque vous choisissez ce fournisseur et lancez une demande.").font(.caption).foregroundStyle(.secondary)
                    Button("Vérifier le moteur") { Task { await model.refreshStatus() } }
                }
            }.formStyle(.grouped).tabItem { Label("Général", systemImage: "slider.horizontal.3") }

            VStack(alignment: .leading, spacing: 14) {
                Text("Dictionnaire personnel").font(.title2)
                Text("Les noms, termes métier et graphies ajoutés ici ne seront plus signalés comme fautes d’orthographe.").font(.caption).foregroundStyle(.secondary)
                HStack {
                    TextField("Ajouter un mot", text: $newWord).onSubmit { addWord() }
                    Button("Ajouter", action: addWord).disabled(newWord.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                List {
                    ForEach(model.ignoredWords, id: \.self) { word in
                        HStack { Text(word); Spacer(); Button { model.ignoredWords.removeAll { $0 == word } } label: { Image(systemName: "minus.circle") }.buttonStyle(.borderless) }
                    }
                }
                HStack {
                    Text("\(model.ignoredRules.count) règle(s) ignorée(s)").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("Réactiver toutes les règles") { model.ignoredRules = [] }.disabled(model.ignoredRules.isEmpty)
                }
            }.padding(25).tabItem { Label("Lexique personnel", systemImage: "text.badge.plus") }

            PersonalRulesView(model: model).tabItem { Label("Règles", systemImage: "checklist") }

            Form {
                Section("Reformulation entièrement locale") {
                    Text("Choisissez un modèle GGUF de type instruct compatible avec llama.cpp. La mémoire nécessaire dépend du modèle ; un modèle volumineux peut dépasser les capacités de votre Mac.").font(.caption).foregroundStyle(.secondary)
                    LabeledContent("Modèle GGUF") {
                        HStack { Text(model.modelPath.isEmpty ? "Aucun modèle choisi" : URL(fileURLWithPath: model.modelPath).lastPathComponent).lineLimit(1).truncationMode(.middle); Button("Choisir…") { selectModel() } }
                    }
                    LabeledContent("Exécutable llama-server") {
                        HStack { Text(model.llamaPath.isEmpty ? "Détection automatique" : URL(fileURLWithPath: model.llamaPath).lastPathComponent).lineLimit(1); Button("Choisir…") { selectRuntime() } }
                    }
                    if !model.llamaPath.isEmpty { Button("Utiliser la détection automatique") { model.llamaPath = "" } }
                    Text("Le changement s’applique à la prochaine reformulation ou relecture du sens.").font(.caption).foregroundStyle(.secondary)
                    if let automaticPath = model.automaticModelPath, model.modelPath != automaticPath {
                        Button("Utiliser le modèle détecté") { model.useAutomaticModel() }
                    }
                    if !model.modelPath.isEmpty { Button("Retirer le modèle des réglages") { model.modelPath = "" } }
                }
                Section("Préparer llama.cpp sur un Mac") {
                    Text("Le script tools/prepare-llama.sh construit un moteur utilisant Metal. Il n’installe et ne télécharge aucun modèle automatiquement.").font(.caption).foregroundStyle(.secondary)
                    Text("La correction grammaticale, les dictionnaires et les guides fonctionnent indépendamment de cette option.").font(.caption).foregroundStyle(.secondary)
                }
            }.formStyle(.grouped).tabItem { Label("Modèle local", systemImage: "cpu") }

            RemotePreferencesView(model: model).tabItem { Label("API", systemImage: "network") }

            VStack(spacing: 18) {
                if let icon = NSApplication.shared.applicationIconImage {
                    Image(nsImage: icon).resizable().interpolation(.high).frame(width: 64, height: 64)
                }
                Text("Sillage").font(.system(size: 30, weight: .medium, design: .rounded))
                Text("Un outil d'aide à la rédaction en français sur votre Mac.").foregroundStyle(.secondary)
                Text("Version \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.0") · macOS 14 ou ultérieur").font(.caption)
                Divider().frame(width: 260)
                Text("Correcteur : Grammalecte, logiciel libre.\nDictionnaires : Wiktionnaire français, extraction Kaikki.\nGuides : rédaction originale du projet Sillage.").font(.caption).multilineTextAlignment(.center).foregroundStyle(.secondary).lineSpacing(6)
                Text("Les licences et attributions complètes sont fournies dans les ressources de l’application et le dossier du projet.").font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 390)
            }.padding(30).tabItem { Label("À propos", systemImage: "info.circle") }
        }
    }
    private func addWord() {
        let word = newWord.trimmingCharacters(in: .whitespacesAndNewlines)
        if !word.isEmpty, !model.ignoredWords.contains(word) { model.ignoredWords.append(word) }
        newWord = ""
    }
    private func selectModel() {
        let panel = NSOpenPanel(); panel.allowsMultipleSelection = false; panel.message = "Sélectionnez un modèle GGUF déjà présent sur ce Mac."
        if panel.runModal() == .OK, let url = panel.url {
            guard url.pathExtension.lowercased() == "gguf" else { model.errorMessage = "Sélectionnez un fichier au format .gguf."; return }
            model.modelPath = url.path
        }
    }
    private func selectRuntime() {
        let panel = NSOpenPanel(); panel.allowsMultipleSelection = false; panel.message = "Sélectionnez l’exécutable local llama-server."
        if panel.runModal() == .OK, let url = panel.url {
            guard FileManager.default.isExecutableFile(atPath: url.path) else { model.errorMessage = "Le fichier choisi n’est pas exécutable."; return }
            model.llamaPath = url.path
        }
    }
}
#endif
