import Foundation
import XCTest
import SillageCore

final class ModelsTests: XCTestCase {
    private func roundTrip<T: Codable & Hashable & Sendable>(_ value: T, file: StaticString = #filePath, line: UInt = #line) throws {
        let data = try JSONEncoder().encode(value)
        XCTAssertEqual(try JSONDecoder().decode(T.self, from: data), value, file: file, line: line)
    }

    func testEveryPublicProtocolTypeRoundTripsWithUnicodeAndProvenance() throws {
        let issue = WritingIssue(id: "accord-1", ruleID: "accord", category: .grammar, severity: .error,
                                 start: 3, length: 5, message: "Accord à vérifier", explanation: "Après 😀",
                                 suggestions: ["élèves"], source: "Grammalecte", guideID: "accord-nom")
        let statistics = TextStatistics(characters: 42, charactersWithoutSpaces: 36, words: 8, sentences: 2,
                                        paragraphs: 1, readingMinutes: 0.04, averageSentenceLength: 4,
                                        readability: 65.5, uniqueWords: 7, lexicalDiversity: 0.875)
        let repetition = Repetition(word: "été", count: 2, ranges: [.init(start: 3, length: 3), .init(start: 9, length: 3)])
        let engine = EngineInfo(name: "Grammalecte", version: "2.3.0", available: true, message: "Local")
        let form = WordForm(form: "chevaux", tags: ["pluriel"])
        let entry = LexicalEntry(id: "cheval-nom", word: "cheval", partOfSpeech: "nom", gender: "masculin",
                                 pronunciation: "ʃə.val", definitions: ["Mammifère équidé."], examples: ["Un cheval blanc."],
                                 synonyms: ["monture"], antonyms: [], etymology: "Du latin.", related: ["équestre"],
                                 forms: [form], source: "Wiktionnaire", sourceURL: "https://fr.wiktionary.org/wiki/cheval",
                                 license: "CC BY-SA 4.0")
        let conjugationForm = ConjugationForm(pronoun: "j’", form: "écris")
        let table = ConjugationTable(mood: "Indicatif", tense: "Présent", forms: [conjugationForm])
        let guide = GuideArticle(id: "accord-nom", title: "L’accord du nom", category: "Grammaire",
                                 summary: "Accorder le nombre.", body: "Un article original.", examples: ["Les élèves."])
        let lexicon = LexiconStatus(entries: 500, path: "/tmp/données", source: "Wiktionnaire")
        let rewriteStatus = RewriteStatus(available: false, model: nil, message: "Choisissez un GGUF local.")
        try roundTrip(issue)
        try roundTrip(issue.range)
        try roundTrip(statistics)
        try roundTrip(repetition)
        try roundTrip(engine)
        try roundTrip(AnalysisResult(issues: [issue], statistics: statistics, repetitions: [repetition], engine: engine))
        try roundTrip(form)
        try roundTrip(entry)
        try roundTrip(LookupResult(entries: [entry], source: entry.source, totalEntries: 500))
        try roundTrip(SearchResult(words: ["été", "élève", "cœur"], totalEntries: 500))
        try roundTrip(conjugationForm)
        try roundTrip(table)
        try roundTrip(ConjugationResult(verb: "écrire", tables: [table], source: "Grammalecte"))
        try roundTrip(guide)
        try roundTrip(GuidesResult(articles: [guide]))
        try roundTrip(lexicon)
        try roundTrip(rewriteStatus)
        try roundTrip(EngineStatus(engine: engine, lexicon: lexicon, rewrite: rewriteStatus))
        try roundTrip(AnalysisOptions(ignoredWords: ["Élodie"], ignoredRules: ["accord"]))
        try roundTrip(RewriteResult(text: "Un été agréable 😀.", model: "/local/français.gguf"))
        try roundTrip(DocumentSnapshot(title: "Été", text: "Bonjour 😀"))
        try roundTrip(TextReplacement(issue: issue, replacement: "élèves"))
    }

    func testContractJSONKeysAndNullOptionalsDecodeWithoutInventingData() throws {
        let json = #"{"entries":[{"id":"élève","word":"élève","partOfSpeech":"nom","gender":null,"pronunciation":null,"definitions":[],"examples":[],"synonyms":[],"antonyms":[],"etymology":null,"related":[],"forms":[],"source":"Source originale","sourceURL":null,"license":"Licence originale"}],"source":"Source originale","totalEntries":1}"#
        let result = try JSONDecoder().decode(LookupResult.self, from: Data(json.utf8))
        XCTAssertEqual(result.entries[0].word, "élève")
        XCTAssertNil(result.entries[0].gender)
        XCTAssertNil(result.entries[0].etymology)
        XCTAssertTrue(result.entries[0].definitions.isEmpty)
        XCTAssertEqual(result.entries[0].license, "Licence originale")
        let keys = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(AnalysisOptions())) as? [String: Any])
        XCTAssertEqual(Set(keys.keys), Set(["language", "reform1990", "checkStyle", "checkTypography", "ignoredWords", "ignoredRules"]))
        XCTAssertEqual(keys["language"] as? String, "fr")
    }

    func testEnumWireValuesAndFrenchLabels() throws {
        XCTAssertEqual(IssueCategory.allCases.map(\.rawValue), ["spelling", "grammar", "typography", "style", "repetition", "inclusive"])
        XCTAssertEqual(IssueSeverity.allCases.map(\.rawValue), ["error", "warning", "info"])
        XCTAssertEqual(IssueCategory.grammar.label, "Grammaire")
        XCTAssertEqual(IssueSeverity.warning.label, "Avertissement")
        for category in IssueCategory.allCases { try roundTrip(category); XCTAssertFalse(category.label.isEmpty) }
        for severity in IssueSeverity.allCases { try roundTrip(severity); XCTAssertFalse(severity.label.isEmpty) }
    }
}
