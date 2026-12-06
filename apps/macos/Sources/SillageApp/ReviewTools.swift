#if os(macOS)
import AppKit
import SwiftUI
import SillageCore

@MainActor
struct StatisticsView: View {
    @ObservedObject var model: WorkspaceModel
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                Text("Le texte en chiffres").font(.headline)
                if let stats = model.analysis?.statistics, model.text.utf16.elementsEqual(model.analyzedText.utf16) {
                    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], alignment: .leading, spacing: 24) {
                        metric("Mots", value: "\(stats.words)")
                        metric("Phrases", value: "\(stats.sentences)")
                        metric("Caractères", value: "\(stats.characters)")
                        metric("Sans espaces", value: "\(stats.charactersWithoutSpaces)")
                        metric("Paragraphes", value: "\(stats.paragraphs)")
                        metric("Mots distincts", value: "\(stats.uniqueWords)")
                        metric("Mots par phrase", value: String(format: "%.1f", stats.averageSentenceLength))
                        metric("Lecture", value: String(format: "%.1f min", stats.readingMinutes))
                    }
                    Divider()
                    Text("Lisibilité estimée").font(.subheadline.weight(.semibold))
                    HStack(alignment: .firstTextBaseline) { Text(String(format: "%.0f", stats.readability)).font(.system(size: 35, weight: .light)); Text("/ 100").foregroundStyle(.secondary) }
                    Text("Indice de Flesch adapté au français, fondé sur une estimation des syllabes. Plus le score est élevé, plus la lecture est généralement facile. Ce score ne mesure ni la justesse ni la qualité littéraire.").font(.caption).foregroundStyle(.secondary).lineSpacing(4)
                    Divider()
                    Text("Fréquence des mots").font(.subheadline.weight(.semibold))
                    ForEach(Array((model.analysis?.repetitions ?? []).prefix(35).enumerated()), id: \.offset) { _, repetition in
                        Button {
                            if let range = repetition.ranges.first { model.selectionRequest = NSRange(location: range.start, length: range.length) }
                        } label: { HStack { Text(repetition.word); Spacer(); Text("\(repetition.count)").foregroundStyle(.secondary) }.font(.system(size: 12)) }.buttonStyle(.plain)
                    }
                } else { Text("Analysez un texte pour afficher ses statistiques.").font(.caption).foregroundStyle(.secondary) }
            }.padding(24)
        }.background(Color(nsColor: .controlBackgroundColor))
    }
    private func metric(_ name: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 5) { Text(value).font(.system(size: 23, weight: .regular, design: .rounded)); Text(name).font(.system(size: 11)).foregroundStyle(.secondary) }
    }
}

@MainActor
struct WordClassInspectionView: View {
    @ObservedObject var model: WorkspaceModel
    var body: some View {
        let source = model.text as NSString
        let ranges = model.inspectionRanges
        VStack(alignment: .leading, spacing: 16) {
            Text("Inspection grammaticale").font(.headline)
            Picker("Afficher", selection: $model.inspectionMode) {
                ForEach(["Verbes", "Noms", "Adjectifs", "Adverbes", "Pronoms"], id: \.self) { Text($0).tag($0) }
            }.onChange(of: model.inspectionMode) { _, _ in model.inspect() }
            Text("\(model.inspectionRanges.count) occurrence(s)").font(.caption).foregroundStyle(.secondary)
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    ForEach(ranges.indices, id: \.self) { index in
                        let range = ranges[index]
                        if range.location >= 0, range.length >= 0, range.location <= source.length, range.length <= source.length - range.location {
                            Button { model.selectionRequest = range } label: { Text(source.substring(with: range)).font(.system(size: 13)).frame(maxWidth: .infinity, alignment: .leading) }.buttonStyle(.plain)
                        }
                    }
                }
            }
            Text("Repérage effectué par l’analyse linguistique locale de macOS. Les catégories proposées peuvent dépendre du contexte et ne constituent pas une analyse syntaxique complète.").font(.system(size: 10)).foregroundStyle(.secondary).lineSpacing(4)
        }.padding(24).background(Color(nsColor: .controlBackgroundColor))
    }
}

@MainActor
struct HistoryView: View {
    @ObservedObject var model: WorkspaceModel
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack { Text("Textes enregistrés").font(.system(size: 16, weight: .medium)); Spacer(); Button("Fermer") { dismiss() }.keyboardShortcut(.cancelAction) }
            Text("Vos textes sont sauvegardés automatiquement sur ce Mac.").font(.caption).foregroundStyle(.secondary)
            List(model.documents) { document in
                HStack {
                    Button { model.openDocument(document) } label: {
                        VStack(alignment: .leading, spacing: 6) { Text(document.title).font(.headline); Text(document.text.prefix(100)).font(.caption).foregroundStyle(.secondary).lineLimit(2); Text(document.updatedAt, style: .date).font(.system(size: 10)).foregroundStyle(.tertiary) }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 6).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                    Button(role: .destructive) { model.deleteDocument(document) } label: { Image(systemName: "trash") }.buttonStyle(.borderless)
                }
            }.overlay { if model.documents.isEmpty { ContentUnavailableView("Aucun texte enregistré", systemImage: "doc", description: Text("Les textes saisis dans le correcteur seront conservés ici.")) } }
        }.padding(16).frame(width: 650, height: 480)
    }
}
#endif
