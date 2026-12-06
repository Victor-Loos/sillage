#if os(macOS)
import AppKit
import SwiftUI
import SillageCore

@MainActor
struct WorkspaceView: View {
    @ObservedObject var model: WorkspaceModel
    @State private var showsInspector = true
    @State private var showsDetectionSearch = false
    @State private var detectionQuery = ""

    var body: some View {
        VStack(spacing: 0) {
            titleBar
            Divider()
            if model.section == .correction {
                revisionBar
                Divider()
            }
            ZStack {
                // Keep NSTextView and its undo stack alive across spaces.
                correction.opacity(model.section == .correction ? 1 : 0)
                    .allowsHitTesting(model.section == .correction)
                    .accessibilityHidden(model.section != .correction)
                switch model.section {
                case .correction: EmptyView()
                case .dictionaries: DictionaryView(model: model)
                case .guides: GuidesView(model: model)
                case .rewrite: RewriteView(model: model)
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            statusBar
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .alert("Sillage", isPresented: Binding(get: { model.errorMessage != nil }, set: { if !$0 { model.errorMessage = nil } })) {
            Button("Fermer", role: .cancel) { model.errorMessage = nil }
        } message: { Text(model.errorMessage ?? "") }
        .sheet(isPresented: $model.showHistory) { HistoryView(model: model) }
        .sheet(isPresented: $model.showBatch) { BatchReviewView(workspace: model) }
        .onDisappear { model.cancelDocumentImport() }
        .onChange(of: model.filter) { _, value in
            if value == .statistics || value == .inspection || !model.visibleIssues.contains(where: { $0.id == model.selectedIssueID }) {
                model.selectedIssueID = nil
            }
            if value == .statistics || value == .inspection { showsInspector = true }
            if value == .inspection { model.inspect() }
        }
    }

    private var titleBar: some View {
        HStack(spacing: 12) {
            Text("Sillage").font(.system(size: 11)).foregroundStyle(.secondary)
            Spacer(minLength: 8)
            spaceButton(.correction)
            spaceButton(.rewrite)
            Spacer(minLength: 8)
            spaceButton(.dictionaries)
            spaceButton(.guides)
            Divider().frame(height: 14)
            Menu {
                Button("Nouveau texte", action: model.newDocument)
                Button("Ouvrir un texte…", action: model.importText)
                Button("Textes enregistrés…") { model.showHistory = true }
                Divider()
                Button("Exporter le texte…", action: model.exportText)
                Button("Imprimer…", action: model.printText)
                Button("Réviser un dossier…") { model.showBatch = true }
            } label: { Image(systemName: "ellipsis.circle") }
                .menuStyle(.borderlessButton).fixedSize().help("Documents et outils")
                .accessibilityLabel("Documents et outils")
            SettingsLink { Image(systemName: "slider.horizontal.3") }.help("Réglages").accessibilityLabel("Réglages")
        }
        .buttonStyle(.plain)
        .padding(.leading, 80).padding(.trailing, 13).frame(height: 42)
    }

    private func spaceButton(_ section: WorkspaceSection) -> some View {
        Button { model.section = section } label: {
            Text(section.rawValue)
                .font(.system(size: 12, weight: model.section == section ? .semibold : .regular))
                .foregroundStyle(model.section == section ? Color.primary : Color.secondary)
                .padding(.horizontal, 2).frame(height: 30)
                .overlay(alignment: .bottom) {
                    if model.section == section { Rectangle().fill(SillageTheme.accent).frame(height: 2) }
                }
                .contentShape(Rectangle())
        }
        .accessibilityAddTraits(model.section == section ? .isSelected : [])
    }

    private var revisionBar: some View {
        HStack(spacing: 3) {
            filterButton("Langue", filter: .language, color: SillageTheme.error)
            filterButton("Typographie", filter: .typography, color: .orange)
            styleMenu
            Divider().frame(height: 13).padding(.horizontal, 6)
            Menu {
                ForEach([RevisionFilter.all, .spelling, .grammar, .repetition, .inclusive], id: \.self) { filter in
                    Button { model.filter = filter } label: {
                        if model.filter == filter { Label(filter.rawValue, systemImage: "checkmark") }
                        else { Text(filter.rawValue) }
                    }
                }
                Divider()
                Button("Formater la typographie", action: model.applyTypography)
                Button("Écouter le texte", action: model.speak)
                Button("Arrêter la lecture", action: model.stopSpeaking)
                Button("Rechercher la sélection", action: model.lookupSelection)
            } label: { Text("Rédaction").font(.system(size: 11)) }
                .menuStyle(.borderlessButton).fixedSize().padding(.horizontal, 5)
            toolButton("Statistiques", filter: .statistics)
            toolButton("Inspection", filter: .inspection)
            Spacer(minLength: 8)
            if showsDetectionSearch {
                TextField("Filtrer les détections", text: $detectionQuery)
                    .textFieldStyle(.plain).font(.system(size: 11)).frame(width: 130)
                    .onExitCommand { showsDetectionSearch = false; detectionQuery = "" }
            }
            Button {
                showsDetectionSearch.toggle()
                if !showsDetectionSearch { detectionQuery = "" }
            } label: { Image(systemName: "magnifyingglass") }
                .help("Filtrer les mots et les explications des détections")
                .accessibilityLabel("Rechercher dans les détections")
            Button { showsInspector.toggle() } label: { Image(systemName: "sidebar.right") }
                .help(showsInspector ? "Masquer les détections" : "Afficher les détections")
                .accessibilityLabel(showsInspector ? "Masquer les détections" : "Afficher les détections")
                .padding(.leading, 8)
        }
        .buttonStyle(.plain).font(.system(size: 11))
        .padding(.horizontal, 10).frame(height: 30)
    }

    private var styleMenu: some View {
        let filters: [RevisionFilter] = [.style, .passive, .negation, .nominal, .impersonal, .repetition, .inclusive, .statistics]
        return Menu {
            ForEach(filters) { filter in
                let title = filter == .style ? "Alertes de style" : filter == .statistics ? "Lisibilité" : filter.rawValue
                Button { model.filter = filter } label: {
                    if model.filter == filter { Label(title, systemImage: "checkmark") }
                    else { Text(title) }
                }
            }
        } label: {
            HStack(spacing: 5) {
                Circle().fill(SillageTheme.accent).frame(width: 5, height: 5)
                Text("Style")
            }
            .padding(.horizontal, 7).padding(.vertical, 4)
            .background(filters.contains(model.filter) ? Color.primary.opacity(0.07) : Color.clear, in: RoundedRectangle(cornerRadius: 2))
        }
        .menuStyle(.borderlessButton).fixedSize()
        .accessibilityLabel("Filtres de style")
    }

    private func filterButton(_ title: String, filter: RevisionFilter, color: Color) -> some View {
        Button { model.filter = filter } label: {
            HStack(spacing: 5) {
                Circle().fill(color).frame(width: 5, height: 5)
                Text(title)
            }
            .padding(.horizontal, 7).padding(.vertical, 4)
            .background(model.filter == filter ? Color.primary.opacity(0.07) : Color.clear, in: RoundedRectangle(cornerRadius: 2))
            .contentShape(Rectangle())
        }
        .accessibilityAddTraits(model.filter == filter ? .isSelected : [])
    }

    private func toolButton(_ title: String, filter: RevisionFilter) -> some View {
        Button { model.filter = model.filter == filter ? .language : filter } label: {
            HStack(spacing: 5) {
                Text(title)
                Image(systemName: "chevron.down").font(.system(size: 7))
            }
            .padding(.horizontal, 7).padding(.vertical, 4)
            .background(model.filter == filter ? Color.primary.opacity(0.07) : Color.clear, in: RoundedRectangle(cornerRadius: 2))
        }
        .accessibilityAddTraits(model.filter == filter ? .isSelected : [])
    }

    private var correction: some View {
        HSplitView {
            editor.frame(minWidth: 430, maxWidth: .infinity, maxHeight: .infinity)
            if showsInspector {
                Group {
                    if model.filter == .statistics { StatisticsView(model: model) }
                    else if model.filter == .inspection { InspectionView(model: model) }
                    else { IssueInspector(model: model, query: detectionQuery) }
                }.frame(minWidth: 240, idealWidth: 300, maxWidth: 360, maxHeight: .infinity)
            }
        }
    }

    private var editor: some View {
        VStack(spacing: 0) {
            HStack(spacing: 7) {
                Image(systemName: "doc.text").font(.system(size: 11)).foregroundStyle(.secondary)
                TextField("Sans titre", text: $model.title)
                    .font(.system(size: 12)).textFieldStyle(.plain)
                    .accessibilityLabel("Titre du texte")
                Spacer(minLength: 8)
                formattingMenu
                Button(action: model.pasteText) { Image(systemName: "doc.on.clipboard") }.help("Coller un texte").accessibilityLabel("Coller un texte")
                Button(action: model.copyText) { Image(systemName: "doc.on.doc") }.help("Copier le texte").accessibilityLabel("Copier le texte").disabled(model.text.isEmpty)
            }
            .buttonStyle(.plain).foregroundStyle(.secondary)
            .padding(.horizontal, 12).frame(height: 28)
            .background(Color(nsColor: .windowBackgroundColor))
            Divider()
            ZStack(alignment: .topLeading) {
                NativeTextEditor(
                    text: $model.text, formatting: model.formatting,
                    formattingRequest: $model.formattingRequest,
                    updateFormatting: { document, source, value in model.acceptFormatting(document: document, source: source, formatting: value) },
                    selection: $model.selection, selectionRequest: $model.selectionRequest,
                    documentID: model.documentID, isCurrentDocument: model.isCurrentDocument,
                    isActive: model.section == .correction,
                    issues: model.hasCurrentAnalysis ? (model.analysis?.issues ?? []) : [],
                    selectedIssueID: model.selectedIssueID, fontSize: model.editorSize,
                    inspectionRanges: model.filter == .inspection ? model.inspectionRanges : [],
                    lookup: model.lookupSelection, selectIssue: model.selectIssue,
                    applySuggestion: { issue, suggestion in model.apply(issue, replacement: suggestion) },
                    ignoreIssue: model.ignore, showGuide: { model.showGuide(id: $0.guideID) }
                ).id(model.documentID)
                if model.text.isEmpty {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("Collez ou saisissez votre texte.").font(.system(size: 16)).foregroundStyle(.tertiary)
                        HStack(spacing: 14) {
                            Button("Coller", action: model.pasteText)
                            Button("Ouvrir un fichier…", action: model.importText)
                        }.font(.system(size: 12)).buttonStyle(.link)
                    }.padding(.horizontal, 29).padding(.top, 24)
                }
            }
        }.background(Color(nsColor: .textBackgroundColor))
    }

    private var formattingMenu: some View {
        Menu {
            Button("Gras") { model.formatSelection(.bold) }.keyboardShortcut("b", modifiers: .command)
            Button("Italique") { model.formatSelection(.italic) }.keyboardShortcut("i", modifiers: .command)
            Button("Souligné") { model.formatSelection(.underline) }.keyboardShortcut("u", modifiers: .command)
            Button("Barré") { model.formatSelection(.strikethrough) }
            Divider()
            Menu("Police") {
                ForEach(["Helvetica Neue", "Times New Roman", "Georgia", "Menlo"], id: \.self) { family in
                    Button(family) { model.formatSelection(.family(family)) }
                }
            }
            Menu("Taille") {
                ForEach([10, 12, 14, 16, 18, 20, 24, 28, 36], id: \.self) { size in
                    Button("\(size) pt") { model.formatSelection(.size(Double(size))) }
                }
            }
            Menu("Couleur") {
                Button("Noir") { model.formatSelection(.color("#202020")) }
                Button("Bleu") { model.formatSelection(.color("#1D4ED8")) }
                Button("Vert") { model.formatSelection(.color("#246C50")) }
                Button("Rouge") { model.formatSelection(.color("#B42318")) }
            }
            Divider()
            Menu("Paragraphe") {
                Button("Aligner à gauche") { model.formatSelection(.alignment(.left)) }
                Button("Centrer") { model.formatSelection(.alignment(.center)) }
                Button("Aligner à droite") { model.formatSelection(.alignment(.right)) }
                Button("Justifier") { model.formatSelection(.alignment(.justified)) }
                Divider()
                Button("Corps de texte") { model.formatSelection(.heading(nil)) }
                ForEach(1...6, id: \.self) { level in Button("Titre \(level)") { model.formatSelection(.heading(level)) } }
                Divider()
                Button("Liste à puces") { model.formatSelection(.list(.bullet)) }
                Button("Liste numérotée") { model.formatSelection(.list(.ordered)) }
                Button("Retirer la liste") { model.formatSelection(.list(nil)) }
            }
        } label: { Image(systemName: "textformat") }
        .menuStyle(.borderlessButton).fixedSize()
        .help("Mettre en forme la sélection ou la saisie")
        .accessibilityLabel("Mise en forme")
    }

    private var statusBar: some View {
        HStack(spacing: 10) {
            if let stats = model.analysis?.statistics, model.hasCurrentAnalysis {
                Text("\(stats.sentences) phrases")
                Text("\(stats.words) mots")
                Text("\(stats.characters) caractères")
            } else {
                Text("\((model.text as NSString).length) caractères")
            }
            if model.section == .correction {
                HStack(spacing: 11) {
                    Button { model.nextIssue(direction: -1) } label: { Image(systemName: "chevron.left") }.help("Détection précédente").accessibilityLabel("Détection précédente")
                    Button {
                        if let issue = model.selectedIssue, let suggestion = issue.suggestions.first { model.apply(issue, replacement: suggestion) }
                    } label: { Image(systemName: "checkmark") }
                        .help("Appliquer la première suggestion")
                        .accessibilityLabel("Appliquer la première suggestion")
                        .disabled(model.selectedIssue?.suggestions.first == nil)
                    Button { if let issue = model.selectedIssue { model.ignore(issue) } } label: { Image(systemName: "xmark") }
                        .help("Ignorer la règle sélectionnée").accessibilityLabel("Ignorer la règle sélectionnée").disabled(model.selectedIssue == nil)
                    Button { model.nextIssue() } label: { Image(systemName: "chevron.right") }.help("Détection suivante").accessibilityLabel("Détection suivante")
                }.disabled(model.visibleIssues.isEmpty).padding(.leading, 3)
            }
            Spacer(minLength: 8)
            if let notice = model.notice {
                Text(notice).lineLimit(1).task(id: notice) {
                    // Completion and cancellation clear these messages. A slow
                    // document operation must keep its progress visible.
                    guard notice != "Import DOCX en cours…", notice != "Export DOCX en cours…" else { return }
                    do { try await Task.sleep(nanoseconds: 4_000_000_000) } catch { return }
                    if model.notice == notice { model.notice = nil }
                }
            } else if model.isAnalyzing {
                ProgressView().controlSize(.mini)
                Text("Analyse…")
            } else if model.status?.engine.available != true {
                Text("Moteur local indisponible").foregroundStyle(.orange)
            } else if model.section == .correction {
                Text("\(model.visibleIssues.count) détections")
            }
            Button { model.analyzeNow() } label: { Image(systemName: "arrow.clockwise") }
                .disabled(model.text.isEmpty).help("Analyser le texte").accessibilityLabel("Analyser le texte")
        }
        .buttonStyle(.plain).font(.system(size: 10)).foregroundStyle(.secondary)
        .padding(.horizontal, 10).frame(height: 24)
    }
}

private struct DetectionGroup: Identifiable {
    var title: String
    var issues: [WritingIssue]
    var id: String { title }
}

@MainActor
struct IssueInspector: View {
    @ObservedObject var model: WorkspaceModel
    var query = ""
    @State private var collapsedGroups: Set<String> = []

    private var groups: [DetectionGroup] {
        let search = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let source = model.text as NSString
        let issues = model.visibleIssues.filter {
            search.isEmpty || sourceText($0, in: source).localizedStandardContains(search) ||
                $0.suggestions.contains { $0.localizedStandardContains(search) } || $0.message.localizedStandardContains(search)
        }
        let byCategory = Dictionary(grouping: issues, by: \.category)
        let definitions: [(String, IssueCategory)] = [
            ("Erreurs", .grammar), ("Mots inconnus", .spelling),
            ("Typographie", .typography), ("Style", .style),
            ("Répétitions", .repetition), ("Inclusivité", .inclusive)
        ]
        return definitions.compactMap { title, category in
            let matches = byCategory[category] ?? []
            return matches.isEmpty ? nil : DetectionGroup(title: title, issues: matches)
        }
    }

    var body: some View {
        let groups = self.groups
        VStack(alignment: .leading, spacing: 0) {
            Text(model.filter == .all ? "Détections" : model.filter.rawValue)
                .font(.system(size: 13, weight: .semibold))
                .padding(.horizontal, 12).frame(height: 28, alignment: .leading)
            Divider()
            if let engine = model.analysis?.engine, !engine.available {
                Text(engine.message ?? "Le moteur grammatical est indisponible.")
                    .font(.system(size: 11)).foregroundStyle(.orange).padding(12)
            }
            if groups.isEmpty {
                Text(model.text.isEmpty ? "Les détections apparaîtront ici." : model.isAnalyzing ? "Analyse en cours…" : query.isEmpty ? "Aucune détection dans ce filtre." : "Aucune détection correspondante.")
                    .font(.system(size: 12)).foregroundStyle(.secondary).padding(14)
                Spacer()
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(groups) { group in
                                groupHeader(group)
                                if !collapsedGroups.contains(group.id) {
                                    ForEach(group.issues) { issue in issueRow(issue).id(issue.id) }
                                }
                            }
                        }.padding(.vertical, 8)
                    }
                    .onChange(of: model.selectedIssueID, initial: true) { _, value in
                        guard let value, let group = groups.first(where: { $0.issues.contains(where: { $0.id == value }) }) else { return }
                        collapsedGroups.remove(group.id)
                        // Let SwiftUI insert a collapsed group's rows before
                        // asking ScrollViewReader to find the selected row.
                        DispatchQueue.main.async {
                            guard model.selectedIssueID == value else { return }
                            proxy.scrollTo(value, anchor: .center)
                        }
                    }
                }
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(Color(nsColor: .textBackgroundColor))
    }

    private func groupHeader(_ group: DetectionGroup) -> some View {
        Button {
            if !collapsedGroups.insert(group.id).inserted { collapsedGroups.remove(group.id) }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: collapsedGroups.contains(group.id) ? "chevron.right" : "chevron.down").font(.system(size: 8))
                Text(group.title).fontWeight(.medium)
                Text("(\(group.issues.count))").foregroundStyle(.secondary)
                Spacer()
            }
            .font(.system(size: 12)).padding(.horizontal, 12).padding(.top, 8).padding(.bottom, 5)
            .contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityLabel("\(group.title), \(group.issues.count) détections")
            .accessibilityValue(collapsedGroups.contains(group.id) ? "Replié" : "Déplié")
    }

    private func issueRow(_ issue: WritingIssue) -> some View {
        let original = sourceText(issue)
        let replacement = issue.suggestions.first.map { $0.isEmpty ? "Supprimer" : $0 } ?? "-"
        return Button { model.selectIssue(issue) } label: {
            HStack(spacing: 10) {
                Text(original).foregroundStyle(.primary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text(replacement).foregroundStyle(issue.suggestions.isEmpty ? Color.secondary : SillageTheme.suggestion)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .font(.system(size: 12)).lineLimit(1).truncationMode(.tail)
            .padding(.leading, 22).padding(.trailing, 12).frame(height: 24)
            .background(model.selectedIssueID == issue.id ? Color.primary.opacity(0.075) : Color.clear)
            .overlay(alignment: .leading) {
                if model.selectedIssueID == issue.id { Rectangle().fill(SillageTheme.accent).frame(width: 2) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("\(original) → \(replacement)\n\(issue.message)")
        .accessibilityLabel("\(original), suggestion : \(replacement). \(issue.message)")
        .accessibilityAddTraits(model.selectedIssueID == issue.id ? .isSelected : [])
        .contextMenu {
            if let suggestion = issue.suggestions.first {
                Button("Corriger") { model.apply(issue, replacement: suggestion) }
            }
            Button("Ignorer la règle") { model.ignore(issue) }
            if issue.category == .spelling { Button("Ajouter au lexique") { model.addWord(issue) } }
            if let id = issue.guideID { Button("Comprendre cette règle") { model.showGuide(id: id) } }
        }
    }

    private func sourceText(_ issue: WritingIssue) -> String {
        sourceText(issue, in: model.text as NSString)
    }

    private func sourceText(_ issue: WritingIssue, in text: NSString) -> String {
        guard issue.start >= 0, issue.length >= 0, issue.start <= text.length, issue.length <= text.length - issue.start else { return "-" }
        guard issue.length > 0 else { return "Insertion" }
        let word = text.substring(with: issue.nsRange).replacingOccurrences(of: "\n", with: "↵").replacingOccurrences(of: "\t", with: "⇥")
        return word.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Espace" : word
    }
}

struct FlowLayout: Layout {
    var spacing: CGFloat = 6
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize { arrange(proposal: proposal, subviews: subviews).size }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let layout = arrange(proposal: ProposedViewSize(width: bounds.width, height: nil), subviews: subviews)
        for (index, point) in layout.points.enumerated() { subviews[index].place(at: CGPoint(x: bounds.minX + point.x, y: bounds.minY + point.y), proposal: .unspecified) }
    }
    private func arrange(proposal: ProposedViewSize, subviews: Subviews) -> (size: CGSize, points: [CGPoint]) {
        let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        let naturalWidth = sizes.reduce(CGFloat.zero) { $0 + $1.width } + CGFloat(max(0, sizes.count - 1)) * spacing
        let width = proposal.width.flatMap { $0.isFinite ? max(0, $0) : nil } ?? naturalWidth
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0
        var points: [CGPoint] = []
        for size in sizes {
            if x > 0, x + size.width > width { x = 0; y += rowHeight + spacing; rowHeight = 0 }
            points.append(CGPoint(x: x, y: y)); x += size.width + spacing; rowHeight = max(rowHeight, size.height)
        }
        return (CGSize(width: width, height: y + rowHeight), points)
    }
}
#endif
