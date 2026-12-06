import Foundation
import SillageCore

struct BatchItem: Identifiable, Sendable {
    let id = UUID()
    let url: URL
    var issues: Int?
    var error: String?
    var result: AnalysisResult?

    func readText() throws -> String {
        let data = try DocumentImportSource.read(url)
        guard let text = String(data: data, encoding: .utf8) else {
            throw CocoaError(.fileReadInapplicableStringEncoding)
        }
        return text
    }

    func readTextOffMain() async throws -> String {
        let worker = Task.detached(priority: .userInitiated) {
            try Task.checkCancellation()
            let text = try readText()
            try Task.checkCancellation()
            return text
        }
        return try await withTaskCancellationHandler {
            try await worker.value
        } onCancel: { worker.cancel() }
    }
}

#if os(macOS)
import AppKit
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class BatchReviewModel: ObservableObject {
    @Published var items: [BatchItem] = []
    @Published var running = false
    @Published var folderName = ""
    @Published var message = ""
    private var task: Task<Void, Never>?
    private var generation = 0

    func chooseFolder() {
        guard !running else { return }
        let panel = NSOpenPanel(); panel.canChooseDirectories = true; panel.canChooseFiles = false
        panel.message = "Les fichiers texte et Markdown de ce dossier seront analysés sans être modifiés."
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        stop()
        folderName = folder.lastPathComponent
        items = []
        let run = generation
        running = true
        task = Task {
            defer { if generation == run { running = false; task = nil } }
            do {
                let worker = Task.detached(priority: .userInitiated) {
                    let urls = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey], options: [.skipsHiddenFiles])
                    var eligible: [URL] = []
                    for url in urls {
                        try Task.checkCancellation()
                        guard ["txt", "md", "markdown", "tex"].contains(url.pathExtension.lowercased()) else { continue }
                        let keys = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                        if keys?.isRegularFile == true, keys?.isSymbolicLink != true { eligible.append(url) }
                    }
                    eligible.sort { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
                    try Task.checkCancellation()
                    return eligible.map { BatchItem(url: $0) }
                }
                let found = try await withTaskCancellationHandler {
                    try await worker.value
                } onCancel: { worker.cancel() }
                guard !Task.isCancelled, generation == run else { return }
                items = found
                message = items.isEmpty ? "Aucun fichier .txt, .md ou .tex trouvé dans ce dossier." : "\(items.count) fichier(s) prêt(s) à être analysé(s)."
            } catch { if !Task.isCancelled, generation == run { message = error.localizedDescription } }
        }
    }

    func start(workspace: WorkspaceModel) {
        guard !running, !items.isEmpty else { return }
        generation += 1
        let run = generation
        let rules = workspace.personalRules
        running = true
        message = "Analyse en cours…"
        for index in items.indices { items[index].issues = nil; items[index].error = nil; items[index].result = nil }
        // Snapshot file identities after releasing previous results, so a rerun
        // does not retain the entire preceding report alongside its replacement.
        let submittedItems = items
        let options = AnalysisOptions(language: "fr", reform1990: workspace.reform1990, checkStyle: workspace.checkStyle, checkTypography: workspace.checkTypography, ignoredWords: workspace.ignoredWords, ignoredRules: workspace.ignoredRules)
        task = Task {
            defer { if generation == run { running = false; task = nil } }
            for (index, item) in submittedItems.enumerated() {
                guard !Task.isCancelled, generation == run else { return }
                do {
                    let input = try await item.readTextOffMain()
                    try Task.checkCancellation()
                    var result = try await workspace.batchEngine.analyze(text: input, options: options)
                    guard !Task.isCancelled, generation == run, items.indices.contains(index), items[index].id == item.id else { return }
                    if options.checkStyle {
                        result = try await PersonalRule.addingIssues(to: result, text: input, rules: rules,
                                                                    checkStyle: true, ignoredRules: options.ignoredRules)
                    }
                    guard !Task.isCancelled, generation == run, items.indices.contains(index), items[index].id == item.id else { return }
                    items[index].result = result; items[index].issues = result.issues.count; items[index].error = nil
                    message = "\(index + 1) / \(submittedItems.count) fichier(s) analysé(s)."
                } catch {
                    guard !Task.isCancelled, generation == run, items.indices.contains(index), items[index].id == item.id else { return }
                    items[index].result = nil; items[index].issues = nil; items[index].error = error.localizedDescription
                }
            }
            message = "Analyse terminée. Les fichiers d’origine sont conservés."
        }
    }

    func stop() {
        generation += 1
        task?.cancel(); task = nil
        if running { message = "Analyse interrompue. Les fichiers sans résultat n’ont pas été analysés." }
        running = false
    }

    func open(_ item: BatchItem, workspace: WorkspaceModel) {
        guard !running else { return }
        let run = generation
        running = true
        task = Task {
            defer { if generation == run { running = false; task = nil } }
            do {
                let content = try await item.readTextOffMain()
                guard !Task.isCancelled, generation == run else { return }
                workspace.newDocument()
                workspace.title = item.url.deletingPathExtension().lastPathComponent
                workspace.text = content
                workspace.analyzeNow()
                workspace.showBatch = false
            } catch { if !Task.isCancelled, generation == run { message = error.localizedDescription } }
        }
    }

    func exportReport() {
        let panel = NSSavePanel(); panel.nameFieldStringValue = "Sillage-rapport.json"; panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let destination = panel.url else { return }
        struct Report: Encodable, Sendable { var file: String; var status: String; var issues: [WritingIssue]; var statistics: TextStatistics?; var error: String? }
        let reports = items.map { Report(file: $0.url.lastPathComponent, status: $0.error != nil ? "error" : ($0.result == nil ? "not_analyzed" : "complete"), issues: $0.result?.issues ?? [], statistics: $0.result?.statistics, error: $0.error) }
        let run = generation
        running = true
        task = Task {
            defer { if generation == run { running = false; task = nil } }
            do {
                let worker = Task.detached(priority: .userInitiated) {
                    try Task.checkCancellation()
                    let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                    let data = try encoder.encode(reports)
                    try Task.checkCancellation()
                    return data
                }
                let data = try await withTaskCancellationHandler {
                    try await worker.value
                } onCancel: { worker.cancel() }
                try await DocumentFileWriter.shared.write(data, to: destination)
                guard !Task.isCancelled, generation == run else { return }
                message = "Rapport enregistré. Les positions du rapport sont exprimées en unités UTF-16."
            } catch { if !Task.isCancelled, generation == run { message = error.localizedDescription } }
        }
    }
}

@MainActor
struct BatchReviewView: View {
    @ObservedObject var workspace: WorkspaceModel
    @StateObject private var batch = BatchReviewModel()
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack { Text("Réviser un dossier").font(.title2); Spacer(); Button("Fermer") { batch.stop(); dismiss() }.keyboardShortcut(.cancelAction) }
            Text("Analyse des fichiers UTF-8 texte, Markdown et LaTeX du premier niveau du dossier. Les détections portent sur le contenu brut, balisage compris. Les originaux ne sont pas modifiés.").font(.caption).foregroundStyle(.secondary).lineSpacing(4)
            HStack {
                Button("Choisir un dossier…", action: batch.chooseFolder).disabled(batch.running)
                Text(batch.folderName).font(.caption).foregroundStyle(.secondary)
                Spacer()
                if batch.running { ProgressView().controlSize(.small); Button("Arrêter", action: batch.stop) }
                else { Button("Analyser") { batch.start(workspace: workspace) }.buttonStyle(.borderedProminent).disabled(batch.items.isEmpty) }
            }
            List(batch.items) { item in
                HStack {
                    Image(systemName: item.error == nil ? "doc.text" : "exclamationmark.triangle").foregroundStyle(item.error == nil ? Color.secondary : Color.orange)
                    VStack(alignment: .leading, spacing: 4) { Text(item.url.lastPathComponent); if let error = item.error { Text(error).font(.caption).foregroundStyle(.orange) } }
                    Spacer()
                    if let count = item.issues { Text("\(count) détection(s)").font(.caption).foregroundStyle(count == 0 ? SillageTheme.accent : Color.secondary) }
                    Button("Ouvrir") {
                        batch.open(item, workspace: workspace)
                    }.buttonStyle(.borderless).disabled(batch.running)
                }.padding(.vertical, 5)
            }
            HStack {
                Text(batch.message).font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Exporter le rapport…", action: batch.exportReport).disabled(batch.running || !batch.items.contains { $0.result != nil || $0.error != nil })
            }
        }.padding(25).frame(width: 780, height: 540).onDisappear { batch.stop() }
    }
}
#endif
