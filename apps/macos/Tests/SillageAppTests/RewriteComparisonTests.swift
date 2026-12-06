import Foundation
import XCTest
@testable import SillageApp
import SillageCore

final class RewriteComparisonTests: XCTestCase {
    private func assertRoundTrip(_ original: String, _ proposal: String,
                                 file: StaticString = #filePath, line: UInt = #line) throws {
        let comparison = RewriteComparison(snapshot: .init(documentID: UUID(), original: original, proposal: proposal))
        XCTAssertFalse(comparison.exceedsLimit, file: file, line: line)
        var previousEnd = 0
        for change in comparison.changes {
            XCTAssertGreaterThanOrEqual(change.originalRange.location, previousEnd, file: file, line: line)
            let oldRange = try XCTUnwrap(Range(change.originalRange, in: original), file: file, line: line)
            let newRange = try XCTUnwrap(Range(change.proposalRange, in: proposal), file: file, line: line)
            XCTAssertTrue(String(original[oldRange]).utf16.elementsEqual(change.before.utf16), file: file, line: line)
            XCTAssertTrue(String(proposal[newRange]).utf16.elementsEqual(change.after.utf16), file: file, line: line)
            previousEnd = NSMaxRange(change.originalRange)
        }
        let edits = comparison.changes.map { TextReplacement(range: TextRange($0.originalRange), replacement: $0.after) }
        let rebuilt = try TextMutation.applyAll(edits, to: original)
        XCTAssertTrue(rebuilt.utf16.elementsEqual(proposal.utf16), "La reconstruction doit préserver les unités UTF-16 exactes", file: file, line: line)
    }

    func testUnchangedTextHasNoChanges() {
        let source = "Nous préservons le sens. 👩🏽‍💻"
        let comparison = RewriteComparison(snapshot: .init(documentID: UUID(), original: source, proposal: source))
        XCTAssertFalse(comparison.exceedsLimit)
        XCTAssertTrue(comparison.changes.isEmpty)
    }

    func testAsyncComparisonMatchesSynchronousResult() async {
        let input = RewriteSnapshot(documentID: UUID(), original: "Elle écrit à Paris. 😀", proposal: "Elle rédige à Lyon. 😀")
        let result = await RewriteComparison.compute(snapshot: input)
        XCTAssertEqual(result?.changes, RewriteComparison(snapshot: input).changes)
    }

    func testCancelledComparisonHasNoPublishableResult() async {
        let input = RewriteSnapshot(documentID: UUID(), original: "Avant", proposal: "Après")
        let result = await Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return await RewriteComparison.compute(snapshot: input)
        }.value
        XCTAssertNil(result)
    }

    func testInsertionsAndDeletionsAtDocumentEdges() throws {
        for (old, new) in [("", "Bonjour."), ("Bonjour.", ""), ("Bonjour", "Bonjour !"),
                           ("Bonjour", "Chère amie, Bonjour"), ("À bientôt !", "À bientôt"),
                           ("Préface. Le texte. Conclusion.", "Le texte.")] {
            try assertRoundTrip(old, new)
        }
    }

    func testIndependentFrenchEditsReconstructCompleteProposal() throws {
        try assertRoundTrip("J’ai récemment acheté cet appareil. Il ne fonctionne pas correctement. Aidez-moi.",
                            "J’ai acheté cet appareil. Il fonctionne mal. Pourriez-vous m’aider ?")
        try assertRoundTrip("Elle n’a pas accepté les 12 propositions le 14 juin.",
                            "Le 14 juin, elle n’a pas accepté les 12 propositions.")
    }

    func testGraphemeAndSurrogateBoundaries() throws {
        let cases = [("👩🏽‍💻 travaille à Lyon.", "👨‍👩‍👧‍👦 travaille à Paris."),
                     ("Une œuvre de cœur, 🇫🇷 !", "Une œuvre du cœur, 🇧🇪 !"),
                     ("café", "cafe\u{301}"), ("e\u{301}lan", "élan !"),
                     ("𐐀 et 𝄞", "𝄞 puis 𐐀"), ("a\r\nb\tc", "a\nb c")]
        for (old, new) in cases { try assertRoundTrip(old, new) }
    }

    func testWhitespaceAndPunctuationAreRealChanges() throws {
        for (old, new) in [("Bonjour !", "Bonjour\u{00A0}!"), ("a\tb", "a b"),
                           ("Un, deux.", "Un ; deux…"), ("\nTexte\n", "Texte"),
                           ("Il  écrit.", "Il écrit.")] {
            try assertRoundTrip(old, new)
        }
    }

    func testMixedUnicodeTokensReconstructWithoutChangingScalarBoundaries() throws {
        let fragments = ["mot", "é", "e\u{301}", "\u{301}", "😀", "👩🏽‍💻", "🇫🇷", " ", "\t", "\r\n", ",", "!", "\0"]
        var state: UInt64 = 0x53494C4C414745
        func next(_ limit: Int) -> Int {
            state = state &* 6_364_136_223_846_793_005 &+ 1
            return Int((state >> 32) % UInt64(limit))
        }
        for _ in 0..<150 {
            let original = (0..<30).map { _ in fragments[next(fragments.count)] }.joined()
            let proposal = (0..<30).map { _ in fragments[next(fragments.count)] }.joined()
            try assertRoundTrip(original, proposal)
        }
    }

    func testSnapshotsDistinguishDocumentsAndUnicodeRepresentations() {
        let document = UUID()
        let a = RewriteSnapshot(documentID: document, original: "é", proposal: "café")
        let identical = RewriteSnapshot(documentID: document, original: "é", proposal: "café")
        let decomposed = RewriteSnapshot(documentID: document, original: "e\u{301}", proposal: "café")
        let otherDocument = RewriteSnapshot(documentID: UUID(), original: "é", proposal: "café")
        XCTAssertEqual(a, identical)
        XCTAssertNotEqual(a, decomposed)
        XCTAssertNotEqual(a, otherDocument)
        XCTAssertEqual(Set([a, identical, decomposed, otherDocument]).count, 3)
    }

    func testExtensiveChangesStayCompleteWhenGrouped() throws {
        let original = String(repeating: "premier, ", count: 700)
        let proposal = String(repeating: "second; ", count: 700)
        let comparison = RewriteComparison(snapshot: .init(documentID: UUID(), original: original, proposal: proposal))
        XCTAssertTrue(comparison.groupedChanges)
        try assertRoundTrip(original, proposal)
    }

    func testCharacterLimitAcceptsBoundaryAndRejectsEitherOversizedVersion() throws {
        let boundary = String(repeating: "a", count: 12_000)
        try assertRoundTrip(boundary, String(repeating: "b", count: 12_000))
        for (old, new) in [(boundary + "a", "b"), ("a", boundary + "b")] {
            let comparison = RewriteComparison(snapshot: .init(documentID: UUID(), original: old, proposal: new))
            XCTAssertTrue(comparison.exceedsLimit)
            XCTAssertTrue(comparison.changes.isEmpty)
        }
    }

    func testContextAndWhitespaceLabelsPreserveUserText() {
        let change = RewriteChange(id: 0, originalRange: NSRange(location: 2, length: 2),
                                   proposalRange: NSRange(location: 2, length: 0), before: "\r\n", after: "")
        XCTAssertEqual(change.kind, "Suppression")
        XCTAssertEqual(RewriteChange.display("\r\n", empty: "Vide"), "↵")
        XCTAssertEqual(RewriteChange.display("", empty: "Vide"), "Vide")
        XCTAssertEqual(RewriteChange.display("a\tb", empty: "Vide"), "a\tb")
        XCTAssertEqual(change.context(in: "ab\r\ncd"), "ab\r\ncd")
    }
}
