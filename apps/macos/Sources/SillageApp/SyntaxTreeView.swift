#if os(macOS)
import AppKit
import SwiftUI
import SillageCore

/// A dependency tree of the supplied result. Source selection belongs to the
/// inspection controller, which also checks that the document is still current.
@MainActor
struct SyntaxTreeView: View {
    let result: SyntaxResult
    let select: (TextRange) -> Void

    init(result: SyntaxResult, select: @escaping (TextRange) -> Void) {
        self.result = result
        self.select = select
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 18) {
                if !result.available {
                    Label("Analyse syntaxique indisponible", systemImage: "info.circle")
                        .font(.headline)
                    Text(result.message ?? "Le modèle local doit être préparé.")
                        .foregroundStyle(.secondary)
                } else if result.sentences.isEmpty {
                    Text("Aucune phrase à analyser.").foregroundStyle(.secondary)
                } else {
                    Text("Les liens relient chaque mot à sa tête syntaxique. Cliquez sur un mot pour le retrouver dans le texte.")
                        .font(.caption).foregroundStyle(.secondary)
                    ForEach(result.sentences) { sentence in
                        SyntaxSentenceView(sentence: sentence, select: select)
                    }
                    Text("Analyse statistique : certaines catégories et relations peuvent être erronées.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Text([result.engine, result.model].compactMap { $0 }.joined(separator: " · "))
                    .font(.caption2).foregroundStyle(.secondary).textSelection(.enabled)
            }.padding(20)
        }.background(Color(nsColor: .controlBackgroundColor))
    }
}

@MainActor
private struct SyntaxSentenceView: View {
    let sentence: SyntaxSentence
    let select: (TextRange) -> Void
    @State private var expanded = true

    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(SyntaxOutline.rows(for: sentence.tokens)) { row in
                    tokenRow(row)
                    Divider()
                }
            }.padding(.top, 8)
        } label: {
            Button { select(sentence.range) } label: {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Phrase \(sentence.id + 1)").font(.caption).foregroundStyle(.secondary)
                    Text(sentence.text).font(.system(size: 13, weight: .medium)).lineLimit(3)
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.buttonStyle(.plain).help("Sélectionner la phrase dans le texte")
        }
    }

    private func tokenRow(_ row: SyntaxOutlineRow) -> some View {
        let token = row.token
        let head = row.head
        let featureLabels = token.featureLabels
        return VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                Text(token.head == 0 ? "●" : "└").foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
                Button { if let range = token.range { select(range) } } label: {
                    Text(token.form).font(.system(size: 13, weight: .semibold))
                }.buttonStyle(.plain).disabled(token.range == nil)
                    .help(token.range == nil ? "Plage source non disponible" : "Sélectionner ce mot dans le texte")
                Text("#\(token.id) · \(token.partOfSpeechLabel)")
                    .font(.caption).foregroundStyle(.secondary)
            }
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(token.relationLabel).font(.caption)
                if let head {
                    Text("→").foregroundStyle(.secondary)
                    Button { if let range = head.range { select(range) } } label: {
                        Text("\(head.form) (#\(head.id))").font(.caption)
                    }.buttonStyle(.link).disabled(head.range == nil)
                }
            }
            Text("Lemme : \(token.lemma)")
                .font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
            if !featureLabels.isEmpty {
                Text(featureLabels.joined(separator: " · "))
                    .font(.caption2).foregroundStyle(.secondary).textSelection(.enabled)
            }
            Text("\(token.upos) · \(token.xpos) · \(token.relation)")
                .font(.system(size: 10, design: .monospaced)).foregroundStyle(.tertiary)
        }
        .padding(.vertical, 9)
        .padding(.leading, CGFloat(min(row.depth, 12)) * 14)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
#endif
