#if os(macOS)
import AppKit
import SwiftUI
import SillageCore

@MainActor
struct RewriteView: View {
    @ObservedObject var model: WorkspaceModel
    @State private var comparison: RewriteComparison?
    @State private var selectedChangeID: Int?
    @State private var showsChangePopover = false
    @State private var showsFullProposal = false
    @State private var proposalToRead = ""
    @State private var showsModeHelp = false

    private var snapshot: RewriteSnapshot {
        RewriteSnapshot(documentID: model.documentID, original: model.text, proposal: model.rewriteResult)
    }
    private var currentComparison: RewriteComparison? {
        guard let comparison, comparison.snapshot == snapshot, !model.isRewriting else { return nil }
        return comparison
    }
    private var modeTitle: String {
        switch model.rewriteMode {
        case "shorter": return "Raccourcir"
        case "formal": return "Soutenir"
        case "inclusive": return "Épicéniser"
        case "polish": return "Retoucher"
        case "moderate": return "Modérer"
        default: return "Réécrire"
        }
    }

    var body: some View {
        let input = snapshot
        VStack(spacing: 0) {
            intentionBar
            Divider()
            providerBar
            Divider()
            GeometryReader { geometry in
                HStack(spacing: 0) {
                    documentPane
                    Divider()
                    changesPane.frame(width: min(360, max(280, geometry.size.width * 0.34)))
                }
            }
        }
        .background(Color(nsColor: .textBackgroundColor))
        .task(id: input) {
            comparison = nil; selectedChangeID = nil; showsChangePopover = false
            guard !input.proposal.isEmpty else { return }
            guard let next = await RewriteComparison.compute(snapshot: input),
                  !Task.isCancelled, snapshot == input else { return }
            comparison = next
        }
        .sheet(isPresented: $showsFullProposal) { fullProposal }
    }

    private var intentionBar: some View {
        HStack(spacing: 3) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 3) {
                    intention("Réécrire", mode: "clarity", help: "Clarifier la formulation sans changer le sens")
                    intention("Retoucher", mode: "polish", help: "Retouches minimales de grammaire et de style ; préserver la structure, le style et le sens")
                    intention("Raccourcir", mode: "shorter", help: "Proposer un texte plus concis en préservant les informations essentielles et les nuances")
                    intention("Soutenir", mode: "formal", help: "Proposer un registre professionnel et formel en conservant le sens")
                    intention("Modérer", mode: "moderate", help: "Atténuer le ton agressif sans supprimer la critique ni changer les faits ou les engagements")
                    intention("Épicéniser", mode: "inclusive", help: "Privilégier les formulations épicènes sans changer l’identité ni les pronoms des personnes nommées")
                }
            }
            Button { showsModeHelp.toggle() } label: {
                Image(systemName: "info.circle")
            }
            .buttonStyle(.plain)
            .help("Comprendre l’intention choisie")
            .accessibilityLabel("À propos de l’intention : \(modeTitle)")
            .popover(isPresented: $showsModeHelp) {
                VStack(alignment: .leading, spacing: 10) {
                    Text(modeTitle).font(.headline)
                    Text(modeExplanation).font(.system(size: 12))
                    Text("Choisir une intention ne lance aucune requête. Cliquez sur Reformuler, puis relisez les différences avant d’appliquer.")
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                }.padding(16).frame(width: 300)
            }
            Spacer(minLength: 8)
            if model.isRewriting {
                ProgressView().controlSize(.small).accessibilityLabel("Reformulation en cours")
                Button("Annuler", action: model.cancelRewrite).keyboardShortcut(.cancelAction)
            } else {
                Button(action: model.performRewrite) { Label("Reformuler", systemImage: "pencil.and.outline") }
                    .buttonStyle(.borderedProminent)
                    .disabled(model.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !model.rewriteConfigurationReady)
                    .help("Lancer la reformulation avec le fournisseur et l’intention choisis")
            }
        }
        .font(.system(size: 12)).controlSize(.small)
        .padding(.horizontal, 12).frame(height: 36)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private var modeExplanation: String {
        switch model.rewriteMode {
        case "polish":
            return "Corriger la grammaire et ajuster légèrement le style en conservant la structure, le style et le sens. Éviter une réécriture excessive ; un texte inchangé est possible."
        case "moderate":
            return "Atténuer les formulations agressives ou abruptes en conservant la critique, les réserves et les désaccords. Ne pas ajouter d’accord, modifier les affirmations factuelles ni inventer d’engagement. Un ton déjà mesuré peut rester inchangé."
        case "shorter": return "Raccourcir en conservant les informations essentielles et les nuances."
        case "formal": return "Adopter un registre professionnel et formel, naturel et précis, en conservant le sens."
        case "inclusive": return "Privilégier les formulations épicènes et les noms collectifs quand le sens le permet, sans modifier l’identité ni les pronoms des personnes nommées."
        default: return "Améliorer la clarté et la fluidité sans changer le sens ni ajouter d’information."
        }
    }

    private func intention(_ title: String, mode: String, help: String) -> some View {
        Button { model.rewriteMode = mode } label: {
            Text(title)
                .font(.system(size: 12, weight: model.rewriteMode == mode ? .semibold : .regular))
                .foregroundStyle(model.rewriteMode == mode ? Color.primary : Color.secondary)
                .padding(.horizontal, 9).padding(.vertical, 4)
                .background(model.rewriteMode == mode ? Color.primary.opacity(0.07) : Color.clear,
                            in: RoundedRectangle(cornerRadius: 4))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain).help(help)
        .accessibilityLabel(help)
        .accessibilityAddTraits(model.rewriteMode == mode ? .isSelected : [])
    }

    private var providerBar: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 10) {
                Picker("Fournisseur", selection: $model.rewriteProvider) {
                    ForEach(RewriteProvider.allCases) { provider in Text(provider.label).tag(provider) }
                }.frame(width: 280).controlSize(.small)
                Text(providerModelLabel).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                    .help(providerModelLabel)
                Spacer(minLength: 0)
                SettingsLink { Label("Réglages", systemImage: "slider.horizontal.3") }
                    .font(.system(size: 11)).help("Configurer le modèle local ou le serveur API")
            }
            Label(model.rewriteDestination, systemImage: model.rewriteProvider == .local ? "lock.shield" : "network")
                .font(.system(size: 11)).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
        }
        .padding(.horizontal, 16).padding(.vertical, 9)
        .background(Color(nsColor: .controlBackgroundColor))
    }

    private var providerModelLabel: String {
        if model.rewriteProvider == .compatibleAPI {
            return model.apiConfiguration.model.isEmpty ? "Modèle à configurer" : model.apiConfiguration.model
        }
        return model.modelPath.isEmpty ? "Modèle local à configurer" : URL(fileURLWithPath: model.modelPath).lastPathComponent
    }

    private var documentPane: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Texte original").font(.system(size: 12, weight: .semibold))
                Spacer()
                Text("Lecture seule").font(.system(size: 11)).foregroundStyle(.secondary)
            }.padding(.horizontal, 28).padding(.top, 17).padding(.bottom, 2)
            RewriteAnnotatedText(text: model.text, changes: currentComparison?.changes ?? [],
                                 selectedChangeID: selectedChangeID,
                                 highlightColor: model.rewriteMode == "shorter" ? Color.orange : SillageTheme.accent,
                                 chooseChange: selectChange)
                .overlay {
                    if model.text.isEmpty {
                        VStack(spacing: 12) {
                            Text("Un texte à reformuler").font(.system(size: 17, weight: .medium))
                            Text("Collez votre texte dans l’espace Correction, puis choisissez une intention.")
                                .font(.system(size: 13)).foregroundStyle(.secondary).multilineTextAlignment(.center)
                            Button("Ouvrir la correction") { model.section = .correction }
                        }.padding(32)
                    }
                }
            Divider()
            HStack(spacing: 12) {
                Text("\(model.text.unicodeScalars.count) caractères")
                Spacer(minLength: 0)
                if let comparison = currentComparison, !comparison.changes.isEmpty {
                    Label("Passages modifiés", systemImage: "highlighter").foregroundStyle(SillageTheme.accent)
                }
            }
            .font(.system(size: 10)).foregroundStyle(.secondary)
            .padding(.horizontal, 16).frame(height: 29)
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var changesPane: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Changements").font(.system(size: 13, weight: .semibold))
                Spacer()
                if let comparison = currentComparison, !comparison.exceedsLimit {
                    Text("\(comparison.changes.count)").font(.system(size: 12)).foregroundStyle(.secondary)
                        .accessibilityLabel("\(comparison.changes.count) changements")
                }
            }.padding(.horizontal, 14).padding(.top, 17).padding(.bottom, 10)
            if !model.rewriteResult.isEmpty, !model.isRewriting {
                Button("Lire la version complète") {
                    proposalToRead = model.rewriteResult; showsFullProposal = true
                }.buttonStyle(.link).font(.system(size: 11))
                    .padding(.horizontal, 14).padding(.bottom, 12)
            }
            Divider()
            if let comparison = currentComparison, !comparison.changes.isEmpty {
                changeList(comparison)
            } else {
                comparisonStatus.padding(20).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
            if !model.rewriteResult.isEmpty, !model.isRewriting {
                Divider()
                VStack(alignment: .leading, spacing: 10) {
                    Text("Relisez la proposition : le sens peut avoir changé.")
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                    HStack(spacing: 8) {
                        Button("Tout appliquer", action: model.acceptRewrite)
                            .buttonStyle(.borderedProminent)
                            .disabled(currentComparison == nil || (currentComparison?.changes.isEmpty == true && currentComparison?.exceedsLimit == false))
                            .help("Remplacer tout le document par la version reçue")
                        Button("Copier") { copy(model.rewriteResult) }
                    }.controlSize(.small)
                }.padding(14)
            }
        }.background(Color(nsColor: .textBackgroundColor))
    }

    private func changeList(_ comparison: RewriteComparison) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                Text("Avant").frame(maxWidth: .infinity, alignment: .leading)
                Text("Après").frame(maxWidth: .infinity, alignment: .leading)
                Color.clear.frame(width: 9, height: 1)
            }
            .font(.system(size: 10, weight: .medium)).foregroundStyle(.secondary)
            .padding(.horizontal, 14).padding(.vertical, 9)
            if comparison.groupedChanges {
                Text("Les changements étendus sont regroupés en un passage.")
                    .font(.system(size: 11)).foregroundStyle(.secondary).padding(.horizontal, 14).padding(.bottom, 8)
            }
            ScrollViewReader { reader in
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(comparison.changes) { change in
                            changeRow(change, comparison: comparison).id(change.id)
                        }
                    }
                }
                .onChange(of: selectedChangeID) { _, id in
                    if let id { reader.scrollTo(id, anchor: .center) }
                }
            }
        }
    }

    private func changeRow(_ change: RewriteChange, comparison: RewriteComparison) -> some View {
        Button { selectChange(change.id) } label: {
            HStack(alignment: .top, spacing: 12) {
                Text(RewriteChange.display(change.before, empty: "Ajout"))
                    .foregroundStyle(change.before.isEmpty ? Color.secondary : Color.primary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text(RewriteChange.display(change.after, empty: "Supprimé"))
                    .foregroundStyle(change.after.isEmpty ? Color.secondary : SillageTheme.suggestion)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "chevron.right").font(.system(size: 9)).foregroundStyle(.tertiary).padding(.top, 3)
            }
            .font(.system(size: 12)).lineLimit(2)
            .padding(.horizontal, 14).padding(.vertical, 10)
            .background(selectedChangeID == change.id ? SillageTheme.accent.opacity(0.10) : Color.clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(change.kind) \(change.id + 1). Avant : \(RewriteChange.display(change.before, empty: "aucun texte")). Après : \(RewriteChange.display(change.after, empty: "aucun texte")).")
        .accessibilityHint("Ouvrir le détail et l’action Appliquer ce passage")
        .accessibilityAddTraits(selectedChangeID == change.id ? .isSelected : [])
        .popover(isPresented: Binding(get: {
            showsChangePopover && selectedChangeID == change.id && currentComparison?.snapshot == comparison.snapshot
        }, set: { if !$0, selectedChangeID == change.id { showsChangePopover = false } }), arrowEdge: .leading) {
            RewriteChangeDetail(change: change, comparison: comparison) {
                if model.acceptRewriteChange(change, from: comparison) {
                    showsChangePopover = false; selectedChangeID = nil
                }
            }
        }
    }

    @ViewBuilder
    private var comparisonStatus: some View {
        if model.isRewriting {
            VStack(alignment: .leading, spacing: 10) {
                Text("\(modeTitle)…").font(.system(size: 14, weight: .medium))
                Text(model.rewriteProvider == .local ? "Le modèle travaille sur votre Mac." : "Le serveur choisi prépare votre proposition.")
                    .font(.system(size: 12)).foregroundStyle(.secondary)
                Text("Vous pouvez annuler avec le bouton de la barre d’intentions.")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            }
        } else if !model.rewriteConfigurationReady {
            VStack(alignment: .leading, spacing: 12) {
                Image(systemName: model.rewriteProvider == .local ? "cpu" : "network").foregroundStyle(SillageTheme.accent)
                Text(model.rewriteProvider == .local ? "Choisissez un modèle local" : "Configurez votre serveur API")
                    .font(.system(size: 14, weight: .medium))
                Text(model.rewriteProvider == .local
                     ? "Ajoutez un modèle GGUF et llama.cpp dans les réglages. Votre texte reste sur ce Mac."
                     : "Indiquez l’adresse et le modèle dans les réglages. Le texte sera envoyé uniquement lorsque vous cliquerez sur Reformuler.")
                    .font(.system(size: 12)).foregroundStyle(.secondary).lineSpacing(4)
                SettingsLink { Text("Configurer la reformulation") }.controlSize(.small)
            }
        } else if model.rewriteResult.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("Comparez avant d’appliquer").font(.system(size: 14, weight: .medium))
                Text("Choisissez une intention, puis cliquez sur Reformuler. Les différences avec le texte original apparaîtront ici.")
                    .font(.system(size: 12)).foregroundStyle(.secondary).lineSpacing(4)
                if model.text.unicodeScalars.count > RewriteComparison.characterLimit {
                    Text("La reformulation est limitée à 12 000 caractères.")
                        .font(.system(size: 11)).foregroundStyle(SillageTheme.error)
                }
            }
        } else if let comparison = currentComparison {
            Text(comparison.exceedsLimit
                 ? "La comparaison par passage est limitée à 12 000 caractères par version. La proposition complète reste consultable et copiable."
                 : "La proposition est identique au texte original. Aucun changement à appliquer.")
                .font(.system(size: 12)).foregroundStyle(.secondary).lineSpacing(4)
        } else {
            ProgressView("Comparaison locale…").font(.system(size: 12))
        }
    }

    private var fullProposal: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Version proposée").font(.headline)
                Spacer()
                Button("Copier") { copy(proposalToRead) }
                Button("Fermer") { showsFullProposal = false }.keyboardShortcut(.cancelAction)
            }.padding(16)
            Divider()
            RewriteAnnotatedText(text: proposalToRead, accessibilityTitle: "Version proposée complète, en lecture seule")
        }.frame(minWidth: 540, idealWidth: 680, minHeight: 420, idealHeight: 540)
    }

    private func selectChange(_ id: Int) {
        selectedChangeID = id; showsChangePopover = true
    }
    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}

@MainActor
private struct RewriteChangeDetail: View {
    let change: RewriteChange
    let comparison: RewriteComparison
    let apply: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(change.kind).font(.system(size: 14, weight: .semibold))
                Spacer()
                Text("\(change.id + 1) sur \(comparison.changes.count)").font(.system(size: 11)).foregroundStyle(.secondary)
            }
            Text("Différence entre votre texte et la version reçue. Vérifiez que le sens vous convient.")
                .font(.system(size: 12)).foregroundStyle(.secondary)
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    passage("Avant", text: RewriteChange.display(change.before, empty: "Aucun texte : insertion à cet endroit."), color: .primary)
                    passage("Après", text: RewriteChange.display(change.after, empty: "Ce passage sera supprimé."), color: SillageTheme.suggestion)
                    Divider()
                    passage("Contexte original", text: change.context(in: comparison.snapshot.original), color: .secondary)
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.frame(maxHeight: 330)
            Divider()
            Button("Appliquer ce passage", action: apply).buttonStyle(.borderedProminent)
            Text("Les autres propositions seront effacées. Relancez la reformulation pour continuer.")
                .font(.system(size: 11)).foregroundStyle(.secondary)
        }.padding(20).frame(width: 420)
    }

    private func passage(_ title: String, text: String, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
            Text(text).font(.system(size: 13)).foregroundStyle(color).lineSpacing(4)
                .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
        }
    }
}
#endif
