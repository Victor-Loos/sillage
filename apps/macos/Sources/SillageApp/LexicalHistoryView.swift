#if os(macOS)
import SwiftUI
import SillageCore

@MainActor
struct LexicalHistoryView: View {
    @ObservedObject var controller: AdvancedLexiconController
    let selectionKey: String
    let retry: () -> Void

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 20) {
            if controller.profileKey == selectionKey, let profile = controller.profile {
                if let message = profile.message { note(message) }
                frequencies(profile.frequencies)
                Divider()
                Text("Histoire documentée").font(.system(size: 22, design: .serif))
                note("Les dates ci-dessous sont mentionnées dans les références ou l’étymologie. Elles n’établissent pas la première apparition du mot. Le lien ouvre l’article qui transmet la preuve.")
                if profile.history.isEmpty { note("Aucune preuve historique extraite pour cette notice. Les autres homographes ne sont pas fusionnés.") }
                ForEach(Array(profile.history.enumerated()), id: \.offset) { _, evidence in
                    evidenceView(evidence)
                }
                if !profile.meanings.isEmpty {
                    DisclosureGroup("Sens et registres de la notice sélectionnée") {
                        VStack(alignment: .leading, spacing: 14) {
                            ForEach(profile.meanings, id: \.senseIndex) { meaning in
                                VStack(alignment: .leading, spacing: 5) {
                                    Text("Sens \(meaning.senseIndex + 1)").font(.system(size: 11)).foregroundStyle(.secondary)
                                    ForEach(Array(meaning.definitions.enumerated()), id: \.offset) { _, definition in
                                        Text(definition).font(.system(size: 16, design: .serif)).lineSpacing(4)
                                    }
                                    let labels = meaning.registers + meaning.labels
                                    if !labels.isEmpty { note(labels.joined(separator: ", ")) }
                                }
                            }
                        }.padding(.top, 10)
                    }.font(.system(size: 12))
                }
                Divider()
                DisclosureGroup("Périmètre et sources") {
                    VStack(alignment: .leading, spacing: 7) {
                        note(profile.scope)
                        note(profile.source)
                        note(profile.license)
                    }.padding(.top, 7)
                }.font(.system(size: 12))
            } else if controller.profileKey == selectionKey, controller.profileError != nil {
                note(controller.profileError ?? "Chargement impossible.")
                Button("Réessayer", action: retry).buttonStyle(.link)
            } else {
                ProgressView("Chargement des preuves et fréquences…").controlSize(.small)
            }
        }.textSelection(.enabled)
    }

    @ViewBuilder private func frequencies(_ records: [LexicalCorpusFrequency]) -> some View {
        Text("Fréquences de corpus").font(.system(size: 22, design: .serif))
        note("Occurrences par million dans les livres et les sous-titres de Lexique 3.83. Ces deux corpus ne forment pas une courbe historique. Les lignes ne sont pas additionnées.")
        if records.isEmpty { note("Aucune ligne Lexique disponible pour cette orthographe et cette catégorie. Une absence ne vaut pas zéro.") }
        ForEach(Array(records.enumerated()), id: \.offset) { _, record in
            VStack(alignment: .leading, spacing: 9) {
                HStack(alignment: .firstTextBaseline) {
                    Text(record.word).font(.system(size: 19, design: .serif))
                    Text([record.partOfSpeech, record.gender, record.number].compactMap { $0 }.joined(separator: ", "))
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                }
                Grid(alignment: .leading, horizontalSpacing: 22, verticalSpacing: 7) {
                    GridRow { Text("Par million"); Text("Livres"); Text("Sous-titres") }.foregroundStyle(.secondary)
                    GridRow { Text("Forme"); Text(value(record.booksPerMillion)); Text(value(record.subtitlesPerMillion)) }
                    GridRow { Text("Lemme : " + record.lemma); Text(value(record.lemmaBooksPerMillion)); Text(value(record.lemmaSubtitlesPerMillion)) }
                }.font(.system(size: 12)).monospacedDigit()
                if let syllables = record.syllables {
                    note("\(syllables) syllabe(s) ; code phonémique Lexique : \(record.phonetic)")
                }
                note(record.scope)
                sourceLink(record.sourceURL, title: "Lexique 3.83, documentation et licence")
            }.padding(.vertical, 5)
        }
    }

    private func evidenceView(_ evidence: LexicalHistoryEvidence) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(evidence.kind == "etymology" ? "Contexte étymologique" : "Citation référencée")
                    .font(.system(size: 12, weight: .semibold))
                if let sense = evidence.senseIndex { Text("Sens \(sense + 1)").font(.system(size: 11)).foregroundStyle(.secondary) }
            }
            if evidence.dates.isEmpty { note("Date non renseignée dans cette référence.") }
            else {
                Text(evidence.dates.map(\.label).joined(separator: ", ") + " : date(s) mentionnée(s), portée incertaine")
                    .font(.system(size: 12)).foregroundStyle(Color(red: 65/255, green: 79/255, blue: 124/255))
            }
            Text(evidence.text).font(.system(size: 17, design: .serif)).lineSpacing(5)
            Text(evidence.reference).font(.system(size: 12)).foregroundStyle(.secondary).lineSpacing(3)
            sourceLink(evidence.sourceURL, title: "Article source")
            if let originalURL = evidence.originalURL {
                sourceLink(originalURL, title: "Référence originale liée par la source")
            }
        }.padding(.vertical, 5)
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.system(size: 12)).foregroundStyle(.secondary).lineSpacing(4)
    }

    @ViewBuilder private func sourceLink(_ source: String, title: String) -> some View {
        if let url = URL(string: source), ["https", "http"].contains(url.scheme?.lowercased() ?? "") {
            Link(title, destination: url).font(.system(size: 11))
        }
    }

    private func value(_ frequency: Double?) -> String {
        guard let frequency else { return "Non renseigné" }
        return frequency.formatted(.number.precision(.fractionLength(0...2)).locale(Locale(identifier: "fr_FR")))
    }
}
#endif
