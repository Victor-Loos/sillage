#if os(macOS)
import AppKit
import Combine
import SwiftUI
import UniformTypeIdentifiers
import SillageCore

enum WorkspaceSection: String, CaseIterable, Identifiable {
    case correction = "Correction", dictionaries = "Dictionnaires", guides = "Guides", rewrite = "Reformulation"
    var id: String { rawValue }
    var icon: String {
        switch self {
        case .correction: return "checkmark.circle"
        case .dictionaries: return "character.book.closed"
        case .guides: return "books.vertical"
        case .rewrite: return "pencil.and.outline"
        }
    }
}

enum RevisionFilter: String, CaseIterable, Identifiable {
    case all = "Toutes les détections", language = "Langue", spelling = "Orthographe", grammar = "Grammaire", typography = "Typographie", style = "Style", repetition = "Répétitions", inclusive = "Inclusivité", statistics = "Statistiques", inspection = "Inspection"
    case passive = "Tournures passives", negation = "Négations combinées"
    case nominal = "Locutions nominales", impersonal = "Formules impersonnelles"
    var id: String { rawValue }
    var ruleID: String? {
        switch self {
        case .passive: return "SILLAGE_PASSIVE_CANDIDATE"
        case .negation: return "SILLAGE_DOUBLE_NEGATIVE"
        case .nominal: return "SILLAGE_NOMINAL_CIRCUMLOCUTION"
        case .impersonal: return "SILLAGE_IMPERSONAL_INTRO"
        default: return nil
        }
    }
    var category: String? {
        switch self {
        case .spelling: return "spelling"
        case .grammar: return "grammar"
        case .typography: return "typography"
        case .style, .passive, .negation, .nominal, .impersonal: return "style"
        case .repetition: return "repetition"
        case .inclusive: return "inclusive"
        default: return nil
        }
    }
    var icon: String {
        switch self {
        case .all: return "line.3.horizontal.decrease.circle"
        case .language: return "textformat.abc"
        case .spelling: return "a.square"
        case .grammar: return "textformat.abc"
        case .typography: return "textformat"
        case .style, .passive, .negation, .nominal, .impersonal: return "text.alignleft"
        case .repetition: return "repeat"
        case .inclusive: return "person.2"
        case .statistics: return "chart.bar.xaxis"
        case .inspection: return "viewfinder"
        }
    }
}

@MainActor
final class WorkspaceModel: ObservableObject {
    @Published var section: WorkspaceSection = .correction
    @Published var filter: RevisionFilter = .language
    @Published var text = "" {
        didSet {
            guard !text.utf16.elementsEqual(oldValue.utf16) else { return }
            if let value = formatting, !value.matches(text) {
                formatting = value.matches(oldValue) ? try? value.updatingText(to: text) : nil
            }
            textDidChange()
        }
    }
    @Published var formatting: DocumentFormatting? {
        didSet {
            guard formatting != oldValue else { return }
            invalidateImport()
            invalidateDocumentExport()
            scheduleSave()
        }
    }
    @Published var formattingRequest: RichFormattingRequest?
    private var documentExportTask: Task<Void, Never>?
    private var documentExportGeneration = 0
    @Published var title = "Sans titre" { didSet { if title != oldValue { invalidateImport() }; scheduleSave() } }
    @Published var analysis: AnalysisResult?
    @Published var analyzedText = ""
    @Published var isAnalyzing = false
    @Published var selectedIssueID: String?
    @Published var selection = NSRange(location: 0, length: 0)
    @Published var selectionRequest: NSRange?
    @Published var status: EngineStatus?
    @Published var errorMessage: String?
    @Published var notice: String?
    @Published var documents: [DocumentSnapshot] = []
    @Published var query = "" { didSet { if query != oldValue { scheduleSearch() } } }
    @Published var dictionaryMode = "prefix" { didSet { if dictionaryMode != oldValue { scheduleSearch() } } }
    @Published var searchWords: [String] = []
    @Published var entries: [LexicalEntry] = []
    @Published var lookupWord = ""
    @Published var lookupBusy = false
    @Published private(set) var lexicalDetails: LexicalDetails?
    @Published private(set) var lexicalDetailsBusy = false
    @Published private(set) var lexicalDetailsError: String?
    private(set) var lexicalDetailsWord: String?
    private(set) var lexicalDetailsEntryID: String?
    @Published var conjugation: ConjugationResult?
    @Published var conjugationBusy = false
    @Published var searchBusy = false
    @Published var articles: [GuideArticle] = []
    @Published var guideQuery = "" { didSet { if guideQuery != oldValue { searchGuides() } } }
    @Published var selectedGuideID: String?
    @Published var rewriteMode = "clarity" { didSet { if rewriteMode != oldValue { invalidateRewrite() } } }
    @Published var rewriteResult = ""
    @Published var isRewriting = false
    @Published var favoriteWords: [String] = UserDefaults.standard.stringArray(forKey: "favoriteWords") ?? []
    @Published var recentWords: [String] = UserDefaults.standard.stringArray(forKey: "recentWords") ?? []
    @Published var ignoredWords: [String] = UserDefaults.standard.stringArray(forKey: "ignoredWords") ?? [] { didSet { if ignoredWords != oldValue { revisionPreferencesChanged() } } }
    @Published var ignoredRules: [String] = UserDefaults.standard.stringArray(forKey: "ignoredRules") ?? [] { didSet { if ignoredRules != oldValue { revisionPreferencesChanged() } } }
    @Published var reform1990 = UserDefaults.standard.bool(forKey: "reform1990") { didSet { if reform1990 != oldValue { revisionPreferencesChanged() } } }
    @Published var checkStyle = UserDefaults.standard.object(forKey: "checkStyle") as? Bool ?? true { didSet { if checkStyle != oldValue { revisionPreferencesChanged() } } }
    @Published var checkTypography = UserDefaults.standard.object(forKey: "checkTypography") as? Bool ?? true { didSet { if checkTypography != oldValue { revisionPreferencesChanged() } } }
    @Published var editorSize = WorkspaceModel.initialEditorSize() { didSet { persistPreferences() } }
    @Published var modelPath = UserDefaults.standard.string(forKey: "modelPath") ?? "" { didSet { if modelPath != oldValue { invalidateRewrite(); persistPreferences() } } }
    @Published var llamaPath = UserDefaults.standard.string(forKey: "llamaPath") ?? "" { didSet { if llamaPath != oldValue { invalidateRewrite(); persistPreferences() } } }
    @Published var rewriteProvider: RewriteProvider = RewriteProvider(rawValue: UserDefaults.standard.string(forKey: "rewriteProvider") ?? "") ?? .local {
        didSet { if rewriteProvider != oldValue { invalidateRewrite(); persistAPISettings() } }
    }
    @Published var apiConfiguration: APIConfiguration = UserDefaults.standard.data(forKey: "apiConfiguration").flatMap { try? JSONDecoder().decode(APIConfiguration.self, from: $0) } ?? .init() {
        didSet { if apiConfiguration != oldValue { invalidateRewrite(); persistAPISettings() } }
    }
    @Published var showHistory = false
    @Published var showBatch = false
    @Published var inspectionMode = "Verbes"
    @Published var inspectionRanges: [NSRange] = []
    @Published var personalRules: [PersonalRule] = (UserDefaults.standard.data(forKey: "personalRules").flatMap { try? JSONDecoder().decode([PersonalRule].self, from: $0) }) ?? []

    private let localEngines: LocalEngineClients
    var engine: EngineClient { localEngines.interactive }
    var syntaxEngine: EngineClient { localEngines.syntax }
    var rewriteEngine: EngineClient { localEngines.generative }
    var batchEngine: EngineClient { localEngines.batch }
    let remoteRewriteClient = OpenAICompatibleClient()
    let documentStore: DocumentStore
    let projectRoot: URL
    private(set) var automaticModelPath: String?
    @Published private(set) var documentID = UUID()
    private var hasCurrentDocument = false
    private var documentWriteTask: Task<Void, Never>?
    private var pendingSnapshots: [UUID: DocumentSnapshot] = [:]
    private var documentHistoryGeneration = 0
    private let documentFileWriter = DocumentFileWriter.shared
    private var guideTask: Task<Void, Never>?
    private var lexicalDetailsTask: Task<Void, Never>?
    private var lexicalDetailsGeneration = 0
    private var conjugationTask: Task<Void, Never>?
    private var rewriteTask: Task<Void, Never>?
    private var rewriteGeneration = 0
    private var guideGeneration = 0
    private var rewriteSource: String?
    private var rewriteDocumentID: UUID?
    private var documentImportTask: Task<Void, Never>?
    private var documentImportGeneration = 0
    private var isTerminating = false
    private var analysisTask: Task<Void, Never>?
    private var saveTask: Task<Void, Never>?
    private var searchTask: Task<Void, Never>?
    private var lookupTask: Task<Void, Never>?
    private var analysisGeneration = 0
    @Published private(set) var lookupGeneration = 0
    private var suppressChanges = false
    private var speech = NSSpeechSynthesizer()

    private static func initialEditorSize() -> Double {
        let size = UserDefaults.standard.object(forKey: "editorSize") as? Double ?? 16
        return size.isFinite ? min(28, max(14, size)) : 16
    }

    init() {
        projectRoot = URL(fileURLWithPath: #filePath).resolvingSymlinksInPath().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let resources = Bundle.main.resourceURL ?? projectRoot
        let bundled = resources.appendingPathComponent("backend/sillage/server.py")
        let isAppBundle = Bundle.main.bundleURL.pathExtension.lowercased() == "app"
        let script = isAppBundle ? bundled : projectRoot.appendingPathComponent("engine/sillage/server.py")
        let environment = ProcessInfo.processInfo.environment
        let dataHome = environment["SILLAGE_DATA_HOME"].map { URL(fileURLWithPath: $0).standardizedFileURL }
            ?? projectRoot.deletingLastPathComponent().appendingPathComponent("sillage-data", isDirectory: true)
        let externalData = environment["SILLAGE_DATA_DIR"].map { URL(fileURLWithPath: $0).standardizedFileURL }
            ?? dataHome.appendingPathComponent("Resources", isDirectory: true)
        let data = isAppBundle ? resources.appendingPathComponent("Resources")
            : (FileManager.default.fileExists(atPath: externalData.path) ? externalData : projectRoot.appendingPathComponent("resources"))
        let pythonCandidates = ["/opt/homebrew/bin/python3", "/usr/local/bin/python3", "/usr/bin/python3"]
        let python = isAppBundle ? resources.appendingPathComponent("python/bin/python3").path : (pythonCandidates.first { FileManager.default.isExecutableFile(atPath: $0) } ?? "/usr/bin/python3")
        // A bundled interpreter must not pick up another Python installation or
        // user site-packages from the environment used to launch the app.
        unsetenv("PYTHONHOME"); unsetenv("PYTHONPATH"); setenv("PYTHONNOUSERSITE", "1", 1)
        localEngines = LocalEngineClients(pythonURL: URL(fileURLWithPath: python), scriptURL: script, dataDirectory: data)
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        documentStore = DocumentStore(directory: support.appendingPathComponent("Sillage/Documents", isDirectory: true))
        speech.setVoice(NSSpeechSynthesizer.VoiceName(rawValue: "com.apple.speech.synthesis.voice.thomas"))
        let externalModels = environment["SILLAGE_MODELS_DIR"].map { URL(fileURLWithPath: $0).standardizedFileURL } ?? dataHome.appendingPathComponent("Models")
        let models = isAppBundle ? resources.appendingPathComponent("Models") : externalModels
        Task {
            let profileData = !isAppBundle && !FileManager.default.fileExists(atPath: data.appendingPathComponent("model-profile.json").path)
                ? dataHome.appendingPathComponent("Resources") : data
            await detectModelPath(data: profileData, models: models, isAppBundle: isAppBundle)
            await startup()
        }
    }

    private func detectModelPath(data: URL, models: URL, isAppBundle: Bool) async {
        let initialPath = modelPath
        let detected = await Task.detached(priority: .utility) { () -> URL? in
            let profile = (try? DocumentImportSource.read(data.appendingPathComponent("model-profile.json"), maximumBytes: 65_536))
                .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            let name = profile?["modelFile"] as? String ?? "Ministral-3-8B-Instruct-2512-Q5_K_M.gguf"
            guard name == URL(fileURLWithPath: name).lastPathComponent,
                  URL(fileURLWithPath: name).pathExtension.lowercased() == "gguf" else { return nil }
            let candidate = models.appendingPathComponent(name)
            guard (try? candidate.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
                  FileManager.default.isReadableFile(atPath: candidate.path) else { return nil }
            return candidate
        }.value
        guard let candidate = detected, !isTerminating, modelPath == initialPath else { return }
        let name = candidate.lastPathComponent
        automaticModelPath = candidate.path
        let saved = UserDefaults.standard.string(forKey: "modelPath")
        // Earlier builds could save a detected bundle path as an absolute
        // preference. Resolve that path again when the app has been moved.
        let previous = saved.map { URL(fileURLWithPath: $0).pathComponents } ?? []
        let previousBundleModel = isAppBundle && previous.count >= 5 &&
            previous[previous.count - 5].hasSuffix(".app") &&
            Array(previous.suffix(4)) == ["Contents", "Resources", "Models", name]
        if saved == nil || saved == candidate.path || previousBundleModel {
            modelPath = candidate.path
            UserDefaults.standard.removeObject(forKey: "modelPath")
        }
    }

    func useAutomaticModel() {
        if let automaticModelPath { modelPath = automaticModelPath }
    }

    var hasCurrentAnalysis: Bool {
        // Canonically equivalent strings can have different UTF-16 offsets.
        analysis != nil && text.utf16.elementsEqual(analyzedText.utf16)
    }

    var visibleIssues: [WritingIssue] {
        guard hasCurrentAnalysis else { return [] }
        return (analysis?.issues ?? []).filter { issue in
            if filter == .language { return issue.category == .grammar || issue.category == .spelling }
            if let ruleID = filter.ruleID { return issue.category == .style && issue.ruleID == ruleID }
            return filter.category == nil || issue.category.rawValue == filter.category
        }
    }

    var selectedIssue: WritingIssue? {
        visibleIssues.first { $0.id == selectedIssueID }
    }

    var selectedGuide: GuideArticle? {
        articles.first { $0.id == selectedGuideID } ?? articles.first
    }

    var selectedText: String {
        let string = text as NSString
        guard selection.location >= 0, selection.length > 0, selection.location <= string.length, selection.length <= string.length - selection.location else { return "" }
        return string.substring(with: selection)
    }

    func startup() async {
        searchGuides()
        await refreshStatus()
        await refreshDocuments()
    }

    func refreshStatus() async {
        do { status = try await engine.status() } catch { errorMessage = "Le moteur local n’a pas pu démarrer. \(error.localizedDescription)" }
    }

    func textDidChange() {
        guard !suppressChanges, !isTerminating else { return }
        invalidateImport()
        invalidateDocumentExport()
        if !text.isEmpty { hasCurrentDocument = true }
        selectedIssueID = nil
        selectionRequest = nil
        if filter == .inspection { inspect() } else { inspectionRanges = [] }
        analysis = nil
        analyzedText = ""
        invalidateRewrite()
        analysisGeneration += 1
        analysisTask?.cancel()
        isAnalyzing = false
        scheduleSave()
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return }
        analysisTask = Task {
            do { try await Task.sleep(nanoseconds: 700_000_000) } catch { return }
            guard !Task.isCancelled else { return }
            await performAnalysis()
        }
    }

    func analyzeNow() {
        guard !isTerminating else { return }
        analysisGeneration += 1
        analysisTask?.cancel()
        isAnalyzing = false
        analysisTask = Task { await performAnalysis() }
    }

    func performAnalysis() async {
        let submittedText = text
        let generation = analysisGeneration
        guard !Task.isCancelled else { return }
        guard !submittedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            analysis = nil; analyzedText = ""; isAnalyzing = false
            return
        }
        isAnalyzing = true
        let options = AnalysisOptions(language: "fr", reform1990: reform1990, checkStyle: checkStyle, checkTypography: checkTypography, ignoredWords: ignoredWords, ignoredRules: ignoredRules)
        do {
            var result = try await engine.analyze(text: submittedText, options: options)
            guard generation == analysisGeneration, text.utf16.elementsEqual(submittedText.utf16), !Task.isCancelled else { return }
            result = try await addingPersonalIssues(to: result, text: submittedText)
            guard generation == analysisGeneration, text.utf16.elementsEqual(submittedText.utf16), !Task.isCancelled else { return }
            analysis = result
            analyzedText = submittedText
            isAnalyzing = false
        } catch {
            if generation == analysisGeneration, !Task.isCancelled { errorMessage = error.localizedDescription; isAnalyzing = false }
        }
    }

    func selectIssue(_ issue: WritingIssue) {
        guard hasCurrentAnalysis, analysis?.issues.contains(issue) == true, validIssueRange(issue) else { return }
        section = .correction
        if filter == .statistics || filter == .inspection || !visibleIssues.contains(where: { $0.id == issue.id }) {
            switch issue.category {
            case .spelling, .grammar: filter = .language
            case .typography: filter = .typography
            case .style: filter = .style
            case .repetition: filter = .repetition
            case .inclusive: filter = .inclusive
            }
        }
        selectedIssueID = issue.id
        selection = NSRange(location: issue.start, length: issue.length)
        selectionRequest = selection
    }

    func nextIssue(direction: Int = 1) {
        let issues = visibleIssues
        guard !issues.isEmpty else { return }
        let index = issues.firstIndex { $0.id == selectedIssueID } ?? (direction > 0 ? -1 : 0)
        selectIssue(issues[(index + direction + issues.count) % issues.count])
    }

    func apply(_ issue: WritingIssue, replacement: String) {
        guard hasCurrentAnalysis, analysis?.issues.contains(issue) == true else { return }
        do {
            let edit = try RichTextEdit(text: text, formatting: formatting, range: issue.nsRange, replacement: replacement)
            formatting = edit.formatting
            text = edit.text
            selection = NSRange(location: issue.start, length: (replacement as NSString).length)
            selectionRequest = selection
            analyzeNow()
        }
        catch { errorMessage = error.localizedDescription }
    }

    func applyTypography() {
        guard hasCurrentAnalysis else { return }
        let textLength = (text as NSString).length
        let candidates = (analysis?.issues ?? []).filter { $0.category.rawValue == "typography" && !$0.suggestions.isEmpty && validIssueRange($0, textLength: textLength) }.sorted {
            if $0.start == $1.start { return $0.ruleID < $1.ruleID }
            return $0.start < $1.start
        }
        var chosen: [WritingIssue] = []
        for issue in candidates {
            if let previous = chosen.last, previous.start == issue.start || previous.start + previous.length > issue.start { continue }
            chosen.append(issue)
        }
        do {
            let replacements = chosen.map { TextReplacement(issue: $0, replacement: $0.suggestions[0]) }
            let styles = try formatting?.validated(for: text).replacingAll(replacements)
            let updated = try styles?.sourceText ?? TextMutation.applyAll(replacements, to: text)
            // Assign identity-matched styles before text's observer remaps them.
            formatting = styles
            text = updated
            analyzeNow()
        }
        catch { errorMessage = error.localizedDescription }
    }

    func ignore(_ issue: WritingIssue) {
        if !ignoredRules.contains(issue.ruleID) { ignoredRules.append(issue.ruleID) }
    }

    func addWord(_ issue: WritingIssue) {
        guard hasCurrentAnalysis, analysis?.issues.contains(issue) == true, validIssueRange(issue), issue.length > 0 else { return }
        let value = (text as NSString).substring(with: NSRange(location: issue.start, length: issue.length))
        if !ignoredWords.contains(value) { ignoredWords.append(value) }
    }

    func showGuide(id: String?) {
        section = .guides
        guideQuery = ""
        loadGuides(selecting: id)
    }

    func isCurrentDocument(_ id: UUID) -> Bool { !isTerminating && id == documentID }

    func acceptFormatting(document: UUID, source: String, formatting value: DocumentFormatting) {
        guard !isTerminating, document == documentID, text.utf16.elementsEqual(source.utf16),
              value.matches(source), let safe = try? value.validated(for: source) else { return }
        if formatting != safe { formatting = safe }
    }

    func formatSelection(_ action: RichFormattingAction) {
        guard section == .correction, !isTerminating else { return }
        formattingRequest = RichFormattingRequest(documentID: documentID, sourceText: text, selection: selection, action: action)
    }

    func pasteText() {
        do {
            guard let pasted = try RichTextCodec.pasted(from: .general) else { notice = "Le presse-papiers ne contient pas de texte."; return }
            // Let NSTextView own text, attributes and the inverse undo operation.
            section = .correction
            formattingRequest = RichFormattingRequest(documentID: documentID, sourceText: text, selection: selection, action: .pasteDocument(pasted))
            if title == "Sans titre" { title = String(pasted.string.split(separator: "\n").first.map(String.init)?.prefix(60) ?? "Sans titre") }
            analyzeNow()
        } catch { errorMessage = "Impossible de coller ce texte : \(error.localizedDescription)" }
    }

    func copyText() {
        do {
            try RichTextCodec.copy(RichTextCodec.attributed(text: text, formatting: formatting))
            notice = "Texte copié."
        } catch { errorMessage = error.localizedDescription }
    }

    func newDocument() {
        flushCurrentDocument()
        replaceDocument(id: UUID(), title: "Sans titre", text: "", saved: false)
    }

    func openDocument(_ document: DocumentSnapshot) {
        // Opening the active history entry must not restore an older autosave.
        if document.id != documentID {
            flushCurrentDocument()
            let latest = pendingSnapshots[document.id] ?? document
            replaceDocument(id: latest.id, title: latest.title, text: latest.text, saved: true, formatting: latest.formatting)
        }
        section = .correction; showHistory = false
    }

    private func replaceDocument(id: UUID, title newTitle: String, text newText: String, saved: Bool, formatting newFormatting: DocumentFormatting? = nil) {
        invalidateImport()
        invalidateDocumentExport()
        saveTask?.cancel()
        analysisGeneration += 1; analysisTask?.cancel()
        invalidateRewrite()
        speech.stopSpeaking()
        suppressChanges = true
        formatting = nil; formattingRequest = nil
        documentID = id; title = newTitle; text = newText
        formatting = try? newFormatting?.validated(for: newText)
        hasCurrentDocument = saved || !newText.isEmpty
        analysis = nil; analyzedText = ""; isAnalyzing = false
        selectedIssueID = nil; selection = NSRange(location: 0, length: 0); selectionRequest = nil
        inspectionRanges = []
        suppressChanges = false
        section = .correction
        if filter == .inspection { inspect() }
        analyzeNow()
    }

    func deleteDocument(_ document: DocumentSnapshot) {
        if document.id == documentID {
            // Cancel the autosave before deleting; otherwise it resurrects the file.
            saveTask?.cancel()
            hasCurrentDocument = false
            replaceDocument(id: UUID(), title: "Sans titre", text: "", saved: false)
        }
        pendingSnapshots.removeValue(forKey: document.id)
        let preceding = documentWriteTask
        documentWriteTask = Task {
            await preceding?.value
            do {
                try await documentStore.delete(id: document.id)
                documentHistoryGeneration += 1
                documents.removeAll { $0.id == document.id }
            }
            catch { errorMessage = error.localizedDescription }
        }
    }

    private func currentSnapshot() -> DocumentSnapshot {
        DocumentSnapshot(id: documentID, title: title, text: text, updatedAt: Date(), formatting: formatting)
    }

    private func enqueueSave(_ snapshot: DocumentSnapshot) {
        pendingSnapshots[snapshot.id] = snapshot
        let preceding = documentWriteTask
        documentWriteTask = Task {
            await preceding?.value
            do {
                try await documentStore.save(snapshot)
                documentHistoryGeneration += 1
                // Only this snapshot changed; rereading every saved text and
                // its styles on each autosave makes history size affect typing.
                documents.removeAll { $0.id == snapshot.id }
                let insertion = documents.firstIndex {
                    $0.updatedAt < snapshot.updatedAt ||
                    ($0.updatedAt == snapshot.updatedAt && $0.id.uuidString > snapshot.id.uuidString)
                } ?? documents.endIndex
                documents.insert(snapshot, at: insertion)
                if pendingSnapshots[snapshot.id] == snapshot { pendingSnapshots.removeValue(forKey: snapshot.id) }
            } catch { errorMessage = "Sauvegarde impossible pour « \(snapshot.title) » : \(error.localizedDescription)" }
        }
    }

    private func flushCurrentDocument() {
        saveTask?.cancel()
        if hasCurrentDocument { enqueueSave(currentSnapshot()) }
    }

    func scheduleSave() {
        guard !suppressChanges, !isTerminating else { return }
        saveTask?.cancel()
        let document = documentID
        saveTask = Task {
            do { try await Task.sleep(nanoseconds: 1_200_000_000) } catch { return }
            guard !Task.isCancelled, hasCurrentDocument, document == documentID else { return }
            // Snapshot/style validation belongs after the debounce, rather than
            // repeating it for every text and formatting notification.
            enqueueSave(currentSnapshot())
        }
    }

    func prepareToTerminate() async -> Bool {
        isTerminating = true
        invalidateImport()
        invalidateDocumentExport()
        analysisTask?.cancel(); searchTask?.cancel(); lookupTask?.cancel(); guideTask?.cancel(); conjugationTask?.cancel()
        invalidateLexicalDetails()
        isAnalyzing = false; searchBusy = false; lookupBusy = false; conjugationBusy = false
        invalidateRewrite()
        speech.stopSpeaking()
        for snapshot in Array(pendingSnapshots.values) where snapshot.id != documentID { enqueueSave(snapshot) }
        flushCurrentDocument()
        await documentWriteTask?.value
        guard pendingSnapshots.isEmpty else { isTerminating = false; return false }
        await localEngines.shutdown()
        return true
    }

    func refreshDocuments() async {
        while !Task.isCancelled {
            let generation = documentHistoryGeneration
            do {
                let loaded = try await documentStore.list()
                // A save/delete may have completed while this disk read was
                // queued. Retry so startup still includes all older documents.
                guard generation == documentHistoryGeneration else { continue }
                documents = loaded
                return
            } catch { errorMessage = error.localizedDescription; return }
        }
    }

    private func invalidateImport() {
        documentImportGeneration += 1
        documentImportTask?.cancel()
        documentImportTask = nil
        if notice == "Import DOCX en cours…" { notice = nil }
    }

    func cancelDocumentImport() { invalidateImport() }

    private func importDOCX(_ url: URL) {
        invalidateImport()
        let generation = documentImportGeneration
        let document = documentID
        let sourceText = text
        let sourceFormatting = formatting
        notice = "Import DOCX en cours…"
        documentImportTask = Task {
            do {
                let result = try await engine.importDocument(path: url.path)
                guard !Task.isCancelled, !isTerminating,
                      generation == documentImportGeneration, documentID == document,
                      text.utf16.elementsEqual(sourceText.utf16), formatting == sourceFormatting else { return }
                let importedFormatting = try result.formatting?.validated(for: result.text)
                // Clear the completed task before changing the document.
                documentImportTask = nil
                newDocument()
                title = url.deletingPathExtension().lastPathComponent
                text = result.text
                formatting = importedFormatting
                notice = (["DOCX importé."] + result.warnings).joined(separator: "\n")
                analyzeNow()
            } catch {
                guard !Task.isCancelled, !isTerminating, generation == documentImportGeneration else { return }
                documentImportTask = nil
                notice = nil
                errorMessage = "Impossible d’ouvrir ce DOCX : \(error.localizedDescription)"
            }
        }
    }

    func importText() {
        guard !isTerminating else { return }
        // runModal runs a nested event loop: an earlier DOCX request could
        // otherwise replace the document while this picker is still open,
        // even when the user cancels the new import.
        invalidateImport()
        let panel = NSOpenPanel(); panel.allowedContentTypes = [.plainText, .utf8PlainText, .rtf, .html, UTType(filenameExtension: "md") ?? .plainText, UTType(filenameExtension: "docx") ?? .data]; panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url, !isTerminating else { return }
        if url.pathExtension.lowercased() == "docx" { importDOCX(url); return }
        invalidateImport()
        let generation = documentImportGeneration, document = documentID
        let sourceText = text, sourceFormatting = formatting
        documentImportTask = Task {
            do {
                let worker = Task.detached(priority: .userInitiated) { try DocumentImportSource.read(url) }
                let data = try await withTaskCancellationHandler {
                    try await worker.value
                } onCancel: { worker.cancel() }
                guard !Task.isCancelled, !isTerminating, generation == documentImportGeneration else { return }
                let imported: NSAttributedString
                if ["html", "htm"].contains(url.pathExtension.lowercased()) {
                    imported = try RichHTMLImport.attributed(from: data)
                } else if url.pathExtension.lowercased() == "rtf" {
                    guard data.count <= 8 * 1024 * 1024 else { throw CocoaError(.fileReadTooLarge) }
                    imported = try RichTextCodec.sanitized(NSAttributedString(data: data, options: [.documentType: NSAttributedString.DocumentType.rtf], documentAttributes: nil))
                } else {
                    guard let decoded = String(data: data, encoding: .utf8) else { throw CocoaError(.fileReadInapplicableStringEncoding) }
                    imported = NSAttributedString(string: decoded, attributes: RichTextCodec.base())
                }
                let styles = try RichTextCodec.formatting(imported)
                guard !Task.isCancelled, !isTerminating, generation == documentImportGeneration,
                      documentID == document, text.utf16.elementsEqual(sourceText.utf16), formatting == sourceFormatting else { return }
                documentImportTask = nil
                newDocument(); title = url.deletingPathExtension().lastPathComponent; text = imported.string; formatting = styles; analyzeNow()
            } catch {
                guard !Task.isCancelled, !isTerminating, generation == documentImportGeneration else { return }
                documentImportTask = nil
                errorMessage = "Impossible d’ouvrir ce texte : \(error.localizedDescription)"
            }
        }
    }

    private func invalidateDocumentExport() {
        documentExportGeneration += 1
        documentExportTask?.cancel(); documentExportTask = nil
        if notice == "Export DOCX en cours…" { notice = nil }
    }

    func exportText() {
        guard !isTerminating else { return }
        invalidateDocumentExport()
        let generation = documentExportGeneration, document = documentID
        let sourceText = text, sourceFormatting = formatting
        let panel = NSSavePanel()
        let formats = DocumentExportAccessory(panel: panel)
        panel.accessoryView = formats.view
        panel.isExtensionHidden = false
        panel.nameFieldStringValue = title + ".txt"
        formats.updateFormat()
        guard panel.runModal() == .OK, let url = panel.url, !isTerminating,
              generation == documentExportGeneration,
              document == documentID, text.utf16.elementsEqual(sourceText.utf16),
              formatting == sourceFormatting else { return }
        if formats.format == .docx {
            do { try DocumentExportRequest(path: url.path, text: sourceText, formatting: sourceFormatting).validate() }
            catch { errorMessage = error.localizedDescription; return }
            notice = "Export DOCX en cours…"
            documentExportTask = Task {
                defer { if generation == documentExportGeneration { documentExportTask = nil } }
                do {
                    let result = try await engine.exportDocument(path: url.path, text: sourceText, formatting: sourceFormatting)
                    guard !Task.isCancelled, !isTerminating, generation == documentExportGeneration,
                          documentID == document, text.utf16.elementsEqual(sourceText.utf16),
                          formatting == sourceFormatting else { return }
                    notice = (["DOCX exporté."] + result.warnings).joined(separator: "\n")
                    documentExportTask = nil
                } catch {
                    guard !Task.isCancelled, !isTerminating, generation == documentExportGeneration,
                          documentID == document, text.utf16.elementsEqual(sourceText.utf16),
                          formatting == sourceFormatting else { return }
                    documentExportTask = nil; notice = nil
                    errorMessage = "Impossible d’exporter ce DOCX : \(error.localizedDescription)"
                }
            }
            return
        }
        do {
            let data: Data
            switch formats.format {
            case .rtf:
                let rich = RichTextCodec.attributed(text: sourceText, formatting: sourceFormatting)
                data = try rich.data(from: NSRange(location: 0, length: rich.length), documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf])
            case .html: data = try RichTextCodec.html(text: sourceText, formatting: sourceFormatting)
            default: data = try formats.format.data(for: sourceText)
            }
            documentExportTask = Task {
                defer { if generation == documentExportGeneration { documentExportTask = nil } }
                do {
                    try await documentFileWriter.write(data, to: url)
                    guard !Task.isCancelled, !isTerminating, generation == documentExportGeneration else { return }
                    notice = "Texte exporté."
                } catch {
                    guard !Task.isCancelled, !isTerminating, generation == documentExportGeneration else { return }
                    errorMessage = "Impossible d’exporter ce texte : \(error.localizedDescription)"
                }
            }
        } catch { errorMessage = "Impossible d’exporter ce texte : \(error.localizedDescription)" }
    }

    func printText() {
        let view = NSTextView(frame: NSRect(x: 0, y: 0, width: 540, height: 720))
        view.isVerticallyResizable = true
        let printable = NSMutableAttributedString(string: title + "\n\n", attributes: RichTextCodec.base())
        printable.append(RichTextCodec.attributed(text: text, formatting: formatting))
        view.textStorage?.setAttributedString(printable)
        if let container = view.textContainer, let layout = view.layoutManager {
            container.containerSize = NSSize(width: 540, height: CGFloat.greatestFiniteMagnitude)
            layout.ensureLayout(for: container)
            view.setFrameSize(NSSize(width: 540, height: max(720, layout.usedRect(for: container).maxY + 20)))
        }
        let info = NSPrintInfo.shared.copy() as! NSPrintInfo
        info.horizontalPagination = .fit
        info.verticalPagination = .automatic
        info.isVerticallyCentered = false
        NSPrintOperation(view: view, printInfo: info).run()
    }

    func submitDictionarySearch() {
        if dictionaryMode == "prefix" { lookup(query) }
        else { scheduleSearch() }
    }

    func scheduleSearch() {
        searchTask?.cancel()
        let submitted = query.trimmingCharacters(in: .whitespacesAndNewlines), mode = dictionaryMode
        searchWords = []
        searchBusy = !submitted.isEmpty
        guard !submitted.isEmpty else { return }
        searchTask = Task {
            do {
                try await Task.sleep(nanoseconds: 180_000_000)
                guard !Task.isCancelled else { return }
                let result = try await engine.search(query: submitted, mode: mode, limit: 80)
                guard !Task.isCancelled, query.trimmingCharacters(in: .whitespacesAndNewlines) == submitted, dictionaryMode == mode else { return }
                searchWords = result.words; searchBusy = false
            } catch { if !Task.isCancelled { searchBusy = false; errorMessage = error.localizedDescription } }
        }
    }

    func lookup(_ word: String) {
        let trimmed = word.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        invalidateLexicalDetails()
        section = .dictionaries; lookupWord = trimmed; lookupBusy = true; conjugation = nil; entries = []
        conjugationTask?.cancel(); conjugationBusy = false
        lookupGeneration += 1
        let generation = lookupGeneration
        lookupTask?.cancel()
        lookupTask = Task {
            do {
                let result = try await engine.lookup(word: trimmed)
                guard !Task.isCancelled, generation == lookupGeneration else { return }
                entries = result.entries; lookupBusy = false
                recentWords.removeAll { $0 == trimmed }; recentWords.insert(trimmed, at: 0); recentWords = Array(recentWords.prefix(30))
                UserDefaults.standard.set(recentWords, forKey: "recentWords")
            } catch { if generation == lookupGeneration, !Task.isCancelled { lookupBusy = false; errorMessage = error.localizedDescription } }
        }
    }

    private func invalidateLexicalDetails() {
        lexicalDetailsGeneration += 1
        lexicalDetailsTask?.cancel()
        lexicalDetailsTask = nil
        lexicalDetails = nil
        lexicalDetailsBusy = false
        lexicalDetailsError = nil
        lexicalDetailsWord = nil
        lexicalDetailsEntryID = nil
    }

    func loadLexicalDetails(word: String, entryID: String?, retry: Bool = false) {
        guard !isTerminating, !lookupBusy, !word.isEmpty else { return }
        // Keep failures as a settled state; only explicit retry repeats a request.
        guard retry || lexicalDetailsWord != word || lexicalDetailsEntryID != entryID else { return }
        invalidateLexicalDetails()
        lexicalDetailsWord = word
        lexicalDetailsEntryID = entryID
        lexicalDetailsBusy = true
        let generation = lexicalDetailsGeneration, articleGeneration = lookupGeneration
        lexicalDetailsTask = Task {
            do {
                let result = try await engine.lexicalDetails(word: word, entryID: entryID)
                guard !Task.isCancelled, generation == lexicalDetailsGeneration,
                      articleGeneration == lookupGeneration,
                      lexicalDetailsWord == word, lexicalDetailsEntryID == entryID else { return }
                lexicalDetails = result
                lexicalDetailsBusy = false
            } catch {
                guard !Task.isCancelled, generation == lexicalDetailsGeneration,
                      articleGeneration == lookupGeneration else { return }
                lexicalDetailsBusy = false
                lexicalDetailsError = error.localizedDescription
            }
        }
    }

    func lookupSelection() {
        let word = selectedText.trimmingCharacters(in: .punctuationCharacters.union(.whitespacesAndNewlines))
        if !word.isEmpty { query = word; lookup(word) }
    }

    func conjugate(_ verb: String) {
        let generation = lookupGeneration
        conjugationTask?.cancel()
        conjugation = nil; conjugationBusy = true
        conjugationTask = Task {
            defer { if generation == lookupGeneration, !Task.isCancelled { conjugationBusy = false } }
            do {
                let result = try await engine.conjugate(verb: verb)
                if generation == lookupGeneration, !Task.isCancelled { conjugation = result }
            } catch { if generation == lookupGeneration, !Task.isCancelled { errorMessage = error.localizedDescription } }
        }
    }

    func toggleFavorite(_ word: String) {
        if favoriteWords.contains(word) { favoriteWords.removeAll { $0 == word } } else { favoriteWords.append(word) }
        UserDefaults.standard.set(favoriteWords, forKey: "favoriteWords")
    }

    func searchGuides() { loadGuides(selecting: nil) }

    private func loadGuides(selecting id: String?) {
        guideTask?.cancel()
        guideGeneration += 1
        let generation = guideGeneration, submitted = guideQuery
        guideTask = Task {
            do {
                try await Task.sleep(nanoseconds: 180_000_000)
                let found = try await engine.guides(query: submitted)
                guard !Task.isCancelled, generation == guideGeneration else { return }
                articles = found.articles
                if let id {
                    if articles.contains(where: { $0.id == id }) { selectedGuideID = id }
                    else { notice = "Aucun guide spécifique n’est associé à cette détection."; selectedGuideID = articles.first?.id }
                } else if !articles.contains(where: { $0.id == selectedGuideID }) { selectedGuideID = articles.first?.id }
            } catch { if !Task.isCancelled { errorMessage = error.localizedDescription } }
        }
    }

    private func invalidateRewrite() {
        rewriteGeneration += 1
        rewriteTask?.cancel(); rewriteTask = nil
        isRewriting = false; rewriteResult = ""; rewriteSource = nil; rewriteDocumentID = nil
    }

    var rewriteConfigurationReady: Bool {
        rewriteProvider == .local ? !modelPath.isEmpty : (try? apiConfiguration.endpoint()) != nil
    }

    var rewriteDestination: String {
        if rewriteProvider == .local { return "Modèle local sur votre Mac · aucun envoi de texte" }
        guard let endpoint = try? apiConfiguration.endpoint() else { return "Configurez une adresse API et un modèle valides dans les réglages." }
        return "Le texte sera envoyé à \(endpoint.absoluteString) quand vous cliquerez sur Reformuler."
    }

    func cancelRewrite() { invalidateRewrite() }

    func performRewrite() {
        guard !isTerminating, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, rewriteConfigurationReady, !isRewriting else { return }
        guard text.unicodeScalars.count <= 12_000 else {
            errorMessage = "La reformulation est limitée à 12 000 caractères. Choisissez un texte plus court."
            return
        }
        invalidateRewrite()
        isRewriting = true
        let submitted = text, generation = rewriteGeneration, document = documentID
        let mode = rewriteMode, path = modelPath, runtime = llamaPath.isEmpty ? nil : llamaPath
        let provider = rewriteProvider, api = apiConfiguration
        rewriteTask = Task {
            defer { if generation == rewriteGeneration { isRewriting = false } }
            do {
                try Task.checkCancellation()
                let result: RewriteResult
                if provider == .local {
                    result = try await rewriteEngine.rewrite(text: submitted, mode: mode, modelPath: path, runtimePath: runtime)
                } else {
                    let key = try APIKeychain.load(account: api.credentialAccount) ?? ""
                    result = try await remoteRewriteClient.rewrite(text: submitted, mode: mode, configuration: api, apiKey: key)
                }
                guard !Task.isCancelled, generation == rewriteGeneration, documentID == document, text == submitted else { return }
                rewriteResult = result.text; rewriteSource = submitted; rewriteDocumentID = document
            } catch { if !Task.isCancelled, generation == rewriteGeneration { errorMessage = error.localizedDescription } }
        }
    }

    func acceptRewrite() {
        guard !rewriteResult.isEmpty, rewriteSource == text, rewriteDocumentID == documentID else { return }
        let replacement = rewriteResult
        text = replacement; section = .correction; analyzeNow()
    }

    func speak() { speech.startSpeaking(selectedText.isEmpty ? text : selectedText) }
    func speakWord(_ word: String) { speech.startSpeaking(word) }
    func stopSpeaking() { speech.stopSpeaking() }

    func inspect() {
        let tagger = NSLinguisticTagger(tagSchemes: [.lexicalClass], options: 0)
        tagger.string = text
        let target: NSLinguisticTag
        switch inspectionMode {
        case "Noms": target = .noun
        case "Adjectifs": target = .adjective
        case "Adverbes": target = .adverb
        case "Pronoms": target = .pronoun
        default: target = .verb
        }
        var ranges: [NSRange] = []
        tagger.enumerateTags(in: NSRange(location: 0, length: (text as NSString).length), scheme: .lexicalClass, options: [.omitWhitespace, .omitPunctuation]) { tag, range, _, _ in
            if tag == target { ranges.append(range) }
        }
        inspectionRanges = ranges
    }

    func persistPreferences() {
        let defaults = UserDefaults.standard
        defaults.set(reform1990, forKey: "reform1990"); defaults.set(checkStyle, forKey: "checkStyle"); defaults.set(checkTypography, forKey: "checkTypography")
        defaults.set(editorSize, forKey: "editorSize"); defaults.set(ignoredWords, forKey: "ignoredWords"); defaults.set(ignoredRules, forKey: "ignoredRules")
        // A detected path is relative to the current app/project location. Only
        // an explicit external choice (or an explicit removal) is persistent.
        if modelPath == automaticModelPath { defaults.removeObject(forKey: "modelPath") }
        else { defaults.set(modelPath, forKey: "modelPath") }
        defaults.set(llamaPath, forKey: "llamaPath")
    }

    private func persistAPISettings() {
        let defaults = UserDefaults.standard
        defaults.set(rewriteProvider.rawValue, forKey: "rewriteProvider")
        // Do not retain URL credentials/query strings inadvertently pasted into
        // the endpoint field. Invalid drafts stay visible for correction only.
        guard let components = URLComponents(string: apiConfiguration.baseURL),
              components.user == nil, components.password == nil,
              components.query == nil, components.fragment == nil else { return }
        if let data = try? JSONEncoder().encode(apiConfiguration) { defaults.set(data, forKey: "apiConfiguration") }
    }

    private func revisionPreferencesChanged() {
        persistPreferences()
        analysis = nil; analyzedText = ""; selectedIssueID = nil
        analyzeNow()
    }

    private func validIssueRange(_ issue: WritingIssue, textLength: Int? = nil) -> Bool {
        let length = textLength ?? (text as NSString).length
        return issue.start >= 0 && issue.length >= 0 && issue.start <= length && issue.length <= length - issue.start
    }

    func addingPersonalIssues(to result: AnalysisResult, text: String) async throws -> AnalysisResult {
        try await PersonalRule.addingIssues(to: result, text: text, rules: personalRules,
                                           checkStyle: checkStyle, ignoredRules: ignoredRules)
    }

    func savePersonalRules() {
        if let data = try? JSONEncoder().encode(personalRules) { UserDefaults.standard.set(data, forKey: "personalRules") }
        revisionPreferencesChanged()
    }
}
/// A compact native format picker retained throughout the modal save panel.
@MainActor
private final class DocumentExportAccessory: NSObject {
    let view: NSStackView
    private let popup = NSPopUpButton(frame: .zero, pullsDown: false)
    private weak var panel: NSSavePanel?
    var format: DocumentExportFormat { DocumentExportFormat.allCases[popup.indexOfSelectedItem] }

    init(panel: NSSavePanel) {
        self.panel = panel
        view = NSStackView()
        super.init()
        view.orientation = .horizontal
        view.spacing = 8
        view.addArrangedSubview(NSTextField(labelWithString: "Format :"))
        popup.addItems(withTitles: DocumentExportFormat.allCases.map(\.label))
        popup.target = self
        popup.action = #selector(updateFormat)
        view.addArrangedSubview(popup)
        view.setFrameSize(view.fittingSize)
    }

    @objc func updateFormat() {
        guard let panel else { return }
        let suffix = format.fileExtension
        panel.allowedContentTypes = [UTType(filenameExtension: suffix) ?? .plainText]
        let name = panel.nameFieldStringValue as NSString
        panel.nameFieldStringValue = name.deletingPathExtension + "." + suffix
    }
}
#endif
