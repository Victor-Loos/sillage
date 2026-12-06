#if os(macOS)
import Foundation
import SwiftUI
import SillageCore

struct PersonalRule: Codable, Identifiable, Hashable, Sendable {
    var id = UUID()
    var expression: String
    var replacement: String
    var message: String
    var enabled = true

    func issues(in text: String) -> [WritingIssue] {
        guard enabled, !expression.isEmpty else { return [] }
        let pattern = "(?<![\\p{L}\\p{M}\\p{N}_])" + NSRegularExpression.escapedPattern(for: expression) + "(?![\\p{L}\\p{M}\\p{N}_])"
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return [] }
        var result: [WritingIssue] = []
        regex.enumerateMatches(in: text, range: NSRange(location: 0, length: (text as NSString).length)) { match, _, stop in
            if Task.isCancelled { stop.pointee = true; return }
            guard let match else { return }
            result.append(WritingIssue(id: "personal-\(id)-\(match.range.location)", ruleID: "personal-\(id)", category: .style, severity: .warning, start: match.range.location, length: match.range.length, message: message.isEmpty ? "Expression à examiner : \(expression)" : message, explanation: "Cette détection provient de votre règle personnelle.", suggestions: replacement.isEmpty ? [] : [replacement], source: "Règle personnelle Sillage"))
        }
        return result
    }

    /// Matching and sorting can cover a whole document and many personal rules.
    /// Keep that CPU work off the editor's actor and propagate its cancellation.
    static func addingIssues(to result: AnalysisResult, text: String, rules: [PersonalRule],
                             checkStyle: Bool, ignoredRules: [String]) async throws -> AnalysisResult {
        let worker = Task.detached(priority: .userInitiated) {
            var updated = result
            let ignored = Set(ignoredRules)
            if checkStyle {
                for rule in rules where rule.enabled && !ignored.contains("personal-\(rule.id)") {
                    try Task.checkCancellation()
                    updated.issues += rule.issues(in: text)
                }
            }
            try Task.checkCancellation()
            updated.issues.sort { $0.start == $1.start ? $0.ruleID < $1.ruleID : $0.start < $1.start }
            try Task.checkCancellation()
            return updated
        }
        return try await withTaskCancellationHandler {
            try await worker.value
        } onCancel: { worker.cancel() }
    }
}

@MainActor
struct PersonalRulesView: View {
    @ObservedObject var model: WorkspaceModel
    @State private var expression = ""
    @State private var replacement = ""
    @State private var message = ""
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Vos règles de rédaction").font(.title2)
            Text("Signalez une expression métier, une formulation déconseillée ou un terme à remplacer. Les recherches respectent les limites des mots et ignorent la casse.").font(.caption).foregroundStyle(.secondary)
            HStack {
                TextField("Expression à repérer", text: $expression)
                TextField("Remplacement proposé (facultatif)", text: $replacement)
            }
            HStack {
                TextField("Explication (facultatif)", text: $message)
                Button("Ajouter") {
                    model.personalRules.append(PersonalRule(expression: expression.trimmingCharacters(in: .whitespacesAndNewlines), replacement: replacement, message: message))
                    expression = ""; replacement = ""; message = ""; model.savePersonalRules()
                }.disabled(expression.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            List {
                ForEach(model.personalRules) { rule in
                    HStack {
                        Toggle("", isOn: Binding(get: { model.personalRules.first { $0.id == rule.id }?.enabled ?? false }, set: { value in
                            if let index = model.personalRules.firstIndex(where: { $0.id == rule.id }) { model.personalRules[index].enabled = value; model.savePersonalRules() }
                        })).labelsHidden()
                        VStack(alignment: .leading, spacing: 4) { Text(rule.expression).fontWeight(.medium); if !rule.replacement.isEmpty { Text("Suggestion : \(rule.replacement)").font(.caption).foregroundStyle(.secondary) } }
                        Spacer()
                        Button(role: .destructive) { model.personalRules.removeAll { $0.id == rule.id }; model.savePersonalRules() } label: { Image(systemName: "trash") }.buttonStyle(.borderless)
                    }.padding(.vertical, 5)
                }
            }
        }.padding(25)
    }
}
#endif
