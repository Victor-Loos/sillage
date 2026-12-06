#if os(macOS)
import AppKit
import SwiftUI
import UniformTypeIdentifiers
import SillageCore

private enum DeepInspectionMode: String, CaseIterable {
    case syntax = "Structure syntaxique", meaning = "Sens et cohérence"
}

@MainActor
private final class DeepAnalysisController: ObservableObject {
    @Published var syntax: SyntaxResult?
    @Published var review: SemanticReviewResult?
    @Published var syntaxBusy = false
    @Published var reviewBusy = false
    @Published var error: String?
    private(set) var syntaxInput: InspectionSource?
    private(set) var reviewInput: InspectionSource?
    private var syntaxTask: Task<Void, Never>?
    private var reviewTask: Task<Void, Never>?
    private var generation = 0
    private let engine: EngineClient
    private let localModel: EngineClient

    init(engine: EngineClient, localModel: EngineClient) {
        self.engine = engine; self.localModel = localModel
    }

    var busy: Bool { syntaxBusy || reviewBusy }

    func cancel(clear: Bool = false) {
        generation += 1
        syntaxTask?.cancel(); reviewTask?.cancel()
        syntaxTask = nil; reviewTask = nil
        syntaxBusy = false; reviewBusy = false
        if clear { syntax = nil; review = nil; syntaxInput = nil; reviewInput = nil; error = nil }
    }

    func analyzeSyntax(_ input: InspectionSource, profile: SyntaxProfile) {
        cancel()
        error = nil; syntax = nil; syntaxInput = input; syntaxBusy = true
        let submitted = generation
        syntaxTask = Task {
            do {
                let result = try await engine.syntax(text: input.text, profile: profile, requestTimeout: 180)
                guard !Task.isCancelled, submitted == generation else { return }
                syntax = result; syntaxBusy = false
            } catch {
                guard !Task.isCancelled, submitted == generation else { return }
                self.error = error.localizedDescription; syntaxBusy = false
            }
        }
    }

    func analyzeMeaning(_ input: InspectionSource, modelPath: String?, runtimePath: String?) {
        cancel()
        error = nil; review = nil; reviewInput = input; reviewBusy = true
        let submitted = generation
        reviewTask = Task {
            do {
                let result = try await localModel.semanticReview(text: input.text, modelPath: modelPath, runtimePath: runtimePath)
                guard !Task.isCancelled, submitted == generation else { return }
                review = result; reviewBusy = false
            } catch {
                guard !Task.isCancelled, submitted == generation else { return }
                self.error = error.localizedDescription; reviewBusy = false
            }
        }
    }
}

@MainActor
struct InspectionView: View {
    @ObservedObject var model: WorkspaceModel
    @State private var showsAnalysis = false
    @State private var initialMode: DeepInspectionMode = .syntax

    var body: some View {
        VStack(spacing: 0) {
            WordClassInspectionView(model: model)
            Divider()
            VStack(alignment: .leading, spacing: 10) {
                Button("Analyser la structure syntaxique…") { initialMode = .syntax; showsAnalysis = true }
                Button("Relire le sens et la cohérence…") { initialMode = .meaning; showsAnalysis = true }
                Text("Analyses locales sur demande, avec passages sources consultables.")
                    .font(.system(size: 10)).foregroundStyle(.secondary)
            }.font(.system(size: 12)).padding(18).frame(maxWidth: .infinity, alignment: .leading)
        }
        .sheet(isPresented: $showsAnalysis) { DeepInspectionSheet(model: model, initialMode: initialMode) }
    }
}

@MainActor
private struct DeepInspectionSheet: View {
    @ObservedObject var model: WorkspaceModel
    @StateObject private var controller: DeepAnalysisController
    @State private var mode: DeepInspectionMode
    @State private var selectionOnly = false
    @State private var syntaxProfile: SyntaxProfile = .recommended
    @State private var selection = NSRange(location: 0, length: 0)
    @State private var highlightedRange: NSRange?
    @Environment(\.dismiss) private var dismiss

    init(model: WorkspaceModel, initialMode: DeepInspectionMode) {
        self.model = model
        _mode = State(initialValue: initialMode)
        _controller = StateObject(wrappedValue: DeepAnalysisController(engine: model.syntaxEngine, localModel: model.rewriteEngine))
    }

    private var input: InspectionSource? {
        InspectionSource(documentID: model.documentID, text: model.text,
                         selection: selectionOnly ? TextRange(start: selection.location, length: selection.length) : nil)
    }

    private var inputText: String? {
        guard selectionOnly else { return model.text }
        let source = model.text as NSString
        guard selection.location >= 0, selection.length > 0, selection.location <= source.length,
              selection.length <= source.length - selection.location else { return nil }
        for offset in [selection.location, selection.location + selection.length] where offset < source.length {
            if (0xDC00...0xDFFF).contains(source.character(at: offset)) { return nil }
        }
        return source.substring(with: selection)
    }

    private func current(_ input: InspectionSource?) -> Bool {
        guard let input else { return false }
        guard input.documentID == model.documentID, EditorTextIdentity.sameText(input.fullText, model.text) else { return false }
        return !selectionOnly || input.range == TextRange(start: selection.location, length: selection.length)
    }

    var body: some View {
        let inputText = self.inputText
        let inputLength = inputText?.utf16.count ?? 0
        let canAnalyze = inputLength > 0 && inputLength <= 12_000
            && !(inputText?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        VStack(spacing: 0) {
            HStack(spacing: 14) {
                Text("Inspection du texte").font(.headline)
                Spacer()
                Picker("Analyse", selection: $mode) {
                    ForEach(DeepInspectionMode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.pickerStyle(.segmented).frame(width: 330)
                Button("Fermer") { controller.cancel(); dismiss() }.keyboardShortcut(.cancelAction)
            }.padding(16)
            Divider()
            HStack(spacing: 12) {
                Toggle("Sélection uniquement", isOn: $selectionOnly)
                if mode == .syntax {
                    Picker("Profil", selection: $syntaxProfile) {
                        ForEach(SyntaxProfile.allCases) { Text($0.label).tag($0) }
                    }.frame(width: 160)
                }
                Spacer()
                if controller.busy {
                    ProgressView().controlSize(.small)
                    Button("Annuler") { controller.cancel() }
                } else {
                    Button(mode == .syntax ? "Analyser la structure" : "Relire avec le modèle local") {
                        guard let input else { return }
                        highlightedRange = nil
                        if mode == .syntax { controller.analyzeSyntax(input, profile: syntaxProfile) }
                        else {
                            let path = model.modelPath.trimmingCharacters(in: .whitespacesAndNewlines)
                            controller.analyzeMeaning(input, modelPath: path.isEmpty ? nil : path,
                                                      runtimePath: model.llamaPath.isEmpty ? nil : model.llamaPath)
                        }
                    }.buttonStyle(.borderedProminent)
                        .disabled(!canAnalyze)
                }
            }.font(.system(size: 12)).padding(.horizontal, 16).padding(.vertical, 10)
            if mode == .meaning {
                Text("Pistes de relecture à vérifier dans leur contexte. Modèle local, démarrage uniquement à votre demande ; 12 000 caractères maximum.")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                    .padding(.horizontal, 16).padding(.bottom, 10).frame(maxWidth: .infinity, alignment: .leading)
            }
            if inputLength > 12_000 {
                Text("Sélectionnez un passage plus court pour cette analyse.")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                    .padding(.horizontal, 16).padding(.bottom, 8)
            }
            Divider()
            HSplitView {
                AnalysisSourceText(text: model.text, documentID: model.documentID, highlightedRange: highlightedRange) { selection = $0 }
                    .frame(minWidth: 300, idealWidth: 400, maxWidth: .infinity, maxHeight: .infinity)
                resultPane.frame(minWidth: 360, idealWidth: 460, maxWidth: .infinity, maxHeight: .infinity)
            }
            Divider()
            HStack {
                Text(selectionOnly ? "Sélection : \(inputText?.count ?? 0) caractères" : "Texte entier")
                    .font(.system(size: 10)).foregroundStyle(.secondary)
                Menu("Guides de lecture") {
                    if mode == .syntax {
                        Button("Lire un arbre syntaxique") { openGuide("arbre-syntaxique") }
                        Button("Tête et rattachement") { openGuide("tetes-dependances") }
                        Button("Objets et compléments") { openGuide("objets-complements") }
                        Button("Propositions complétives") { openGuide("propositions-completives") }
                        Button("Infinitif et sujet sous-entendu") { openGuide("infinitives-controle") }
                        Button("Coordination et portée") { openGuide("coordination-et-portee") }
                    } else {
                        Button("Évaluer une observation sur le sens") { openGuide("relecture-interpretation") }
                        Button("Références pronominales") { openGuide("references-pronominales") }
                        Button("Degrés de certitude") { openGuide("modalisation-certitude") }
                    }
                }.fixedSize()
                Spacer()
                Button("Exporter le rapport…", action: exportReport).disabled(!hasCurrentReport)
            }.font(.system(size: 12)).padding(12)
        }
        .frame(minWidth: 840, idealWidth: 980, minHeight: 620, idealHeight: 700)
        .onChange(of: EditorTextIdentity(text: model.text)) { _, _ in controller.cancel(clear: true); highlightedRange = nil; selection = NSRange(location: 0, length: 0) }
        .onChange(of: model.documentID) { _, _ in controller.cancel(clear: true); highlightedRange = nil; selection = NSRange(location: 0, length: 0) }
        .onChange(of: mode) { _, _ in controller.cancel(); controller.error = nil; highlightedRange = nil }
        .onChange(of: syntaxProfile) { _, _ in controller.cancel(clear: true); highlightedRange = nil }
        .onChange(of: selectionOnly) { _, _ in controller.cancel(clear: true); highlightedRange = nil }
        .onChange(of: selection) { _, _ in
            if selectionOnly { controller.cancel(clear: true); highlightedRange = nil }
        }
        .onChange(of: model.modelPath) { _, _ in controller.cancel(clear: true); highlightedRange = nil }
        .onChange(of: model.llamaPath) { _, _ in controller.cancel(clear: true); highlightedRange = nil }
        .onDisappear { controller.cancel() }
    }

    @ViewBuilder private var resultPane: some View {
        if let error = controller.error {
            VStack(alignment: .leading, spacing: 12) {
                Label("Analyse indisponible", systemImage: "info.circle").font(.headline)
                Text(error).font(.system(size: 12)).textSelection(.enabled)
                Spacer()
            }.padding(20).frame(maxWidth: .infinity, alignment: .leading)
        } else if mode == .syntax, current(controller.syntaxInput), let result = controller.syntax {
            SyntaxTreeView(result: result) { show($0, input: controller.syntaxInput) }
        } else if mode == .meaning, current(controller.reviewInput), let result = controller.review {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 20) {
                    Text("Pistes de relecture").font(.headline)
                    if result.observations.isEmpty {
                        Text("Aucune observation exploitable dans ce rapport. Cela ne certifie pas l’absence de difficulté.")
                            .font(.system(size: 12)).foregroundStyle(.secondary)
                    }
                    ForEach(result.observations) { observation in
                        VStack(alignment: .leading, spacing: 9) {
                            Text(observation.kind.label).font(.system(size: 12, weight: .semibold))
                            evidenceButton(observation.evidence)
                            ForEach(Array(observation.related.enumerated()), id: \.offset) { _, proof in evidenceButton(proof) }
                            Text(observation.explanation).font(.system(size: 12)).textSelection(.enabled)
                            Text(observation.question).font(.system(size: 12)).italic().textSelection(.enabled)
                        }
                        Divider()
                    }
                    DisclosureGroup("Périmètre de la revue") {
                        ForEach(Array(result.limitations.enumerated()), id: \.offset) { _, text in
                            Text(text).font(.system(size: 11)).foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 6)
                        }
                    }.font(.system(size: 12))
                    Text("Modèle : " + URL(fileURLWithPath: result.model).lastPathComponent)
                        .font(.system(size: 10)).foregroundStyle(.secondary)
                }.padding(20).frame(maxWidth: .infinity, alignment: .leading)
            }
        } else {
            VStack(alignment: .leading, spacing: 12) {
                Text(controller.busy ? "Analyse en cours…" : "Choisir un passage, puis lancer l’analyse")
                    .font(.headline)
                Text(mode == .syntax ? "Phrases, lemmes, traits grammaticaux et relations entre les mots." : "Ambiguïtés, cohérence, liens logiques, références, ton et degrés de certitude, avec citations vérifiées.")
                    .font(.system(size: 12)).foregroundStyle(.secondary)
                Spacer()
            }.padding(20).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func evidenceButton(_ proof: SemanticEvidence) -> some View {
        Button { show(proof.range, input: controller.reviewInput) } label: {
            Text("« " + proof.quote + " »").font(.system(size: 13, design: .serif))
                .frame(maxWidth: .infinity, alignment: .leading).multilineTextAlignment(.leading)
        }.buttonStyle(.link).help("Repérer ce passage dans le texte source")
    }

    private func show(_ range: TextRange, input: InspectionSource?) {
        guard current(input), let sourceRange = input?.sourceRange(for: range) else { return }
        highlightedRange = NSRange(location: sourceRange.start, length: sourceRange.length)
    }

    private var reportData: Data? {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if mode == .syntax, current(controller.syntaxInput), let result = controller.syntax { return try? encoder.encode(result) }
        if mode == .meaning, current(controller.reviewInput), let result = controller.review { return try? encoder.encode(result) }
        return nil
    }

    private var hasCurrentReport: Bool {
        if mode == .syntax { return controller.syntax != nil && current(controller.syntaxInput) }
        return controller.review != nil && current(controller.reviewInput)
    }

    private func exportReport() {
        guard let data = reportData else { return }
        let panel = NSSavePanel(); panel.allowedContentTypes = [.json]; panel.nameFieldStringValue = "Analyse-Sillage.json"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard reportData == data else {
            controller.error = "Le passage ou les réglages ont changé. Relancez l’analyse avant d’exporter le rapport."
            return
        }
        do { try data.write(to: url, options: .atomic) }
        catch { controller.error = "Impossible d’exporter ce rapport : \(error.localizedDescription)" }
    }

    private func openGuide(_ id: String) {
        controller.cancel()
        model.showGuide(id: id)
        dismiss()
    }
}

@MainActor
private struct AnalysisSourceText: NSViewRepresentable {
    let text: String
    let documentID: UUID
    let highlightedRange: NSRange?
    let selected: (NSRange) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(selected: selected) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView(); scroll.hasVerticalScroller = true; scroll.autohidesScrollers = true
        let editor = NSTextView(frame: .zero)
        editor.isEditable = false; editor.isSelectable = true; editor.isRichText = false
        editor.isVerticallyResizable = true; editor.isHorizontallyResizable = false
        editor.autoresizingMask = [.width]; editor.textContainer?.widthTracksTextView = true
        editor.textContainerInset = NSSize(width: 18, height: 18)
        editor.font = .systemFont(ofSize: 14); editor.textColor = .labelColor
        editor.backgroundColor = .textBackgroundColor
        editor.isContinuousSpellCheckingEnabled = false; editor.isGrammarCheckingEnabled = false
        editor.isAutomaticDataDetectionEnabled = false
        editor.delegate = context.coordinator; scroll.documentView = editor
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let editor = scroll.documentView as? NSTextView else { return }
        context.coordinator.selected = selected; context.coordinator.updating = true
        defer { context.coordinator.updating = false }
        let changedText = context.coordinator.documentID != documentID || !EditorTextIdentity.sameText(editor.string, text)
        if changedText {
            context.coordinator.revision += 1
            context.coordinator.documentID = documentID
            editor.string = text
        }
        if changedText || context.coordinator.highlighted != highlightedRange {
            let length = (text as NSString).length
            editor.layoutManager?.setTemporaryAttributes([:], forCharacterRange: NSRange(location: 0, length: length))
            if let range = highlightedRange, range.location >= 0, range.length > 0,
               range.location <= length, range.length <= length - range.location {
                editor.layoutManager?.addTemporaryAttribute(.backgroundColor, value: NSColor.selectedTextBackgroundColor.withAlphaComponent(0.25), forCharacterRange: range)
                editor.scrollRangeToVisible(range)
            }
        }
        context.coordinator.highlighted = highlightedRange
    }

    @MainActor final class Coordinator: NSObject, NSTextViewDelegate {
        var selected: (NSRange) -> Void
        var updating = false
        var highlighted: NSRange?
        var documentID: UUID?
        var revision = 0
        private var selectionGeneration = 0
        init(selected: @escaping (NSRange) -> Void) { self.selected = selected }
        func textViewDidChangeSelection(_ notification: Notification) {
            guard !updating, let editor = notification.object as? NSTextView else { return }
            let range = editor.selectedRange()
            let submitted = revision
            selectionGeneration &+= 1
            let generation = selectionGeneration
            DispatchQueue.main.async { [weak self] in
                guard let self, self.revision == submitted, self.selectionGeneration == generation else { return }
                self.selected(range)
            }
        }
    }
}
#endif
