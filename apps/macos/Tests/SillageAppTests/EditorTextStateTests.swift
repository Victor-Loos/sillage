import Foundation
import XCTest
import SillageCore
@testable import SillageApp

final class EditorTextStateTests: XCTestCase {
    func testExactIdentityPreservesCanonicalDifferencesAndEmbeddedNUL() {
        for value in ["", "Texte français", "e\u{301} 😀 👩🏽‍💻\r\n", "a\0b"] {
            let copy = String(decoding: Array(value.utf8), as: UTF8.self)
            XCTAssertEqual(EditorTextIdentity(text: value), EditorTextIdentity(text: copy))
        }
        XCTAssertNotEqual(EditorTextIdentity(text: "é"), EditorTextIdentity(text: "e\u{301}"))
        XCTAssertFalse(EditorTextIdentity.sameText("a\0b", "a\0c"))
        XCTAssertFalse(EditorTextIdentity.sameText("😀", "😁"))
        // Exercise the Foundation bridge as well as native contiguous storage.
        let bridged = NSMutableString(string: "Texte 😀 e\u{301}") as String
        XCTAssertTrue(EditorTextIdentity.sameText(bridged, "Texte 😀 e\u{301}"))
    }

    func testFastFinalParagraphTransitionMatchesFullRemapping() throws {
        let sources = ["", "Avant", "😀 café", "e\u{301}\nSuite", "Avant\n", "Avant\r\n", "\n\n"]
        let replacements = ["", "x", "😀", "\n", "\r\n", "Suite\n", "e\u{301}\nAutre"]
        var cases = 0
        for source in sources {
            let paragraphs = DocumentFormatting.lineRanges(in: source).enumerated().map { index, line in
                DocumentParagraph(start: line.location, length: line.length,
                                  alignment: index.isMultiple(of: 2) ? .center : .right,
                                  headingLevel: index % 6 + 1, listKind: .ordered, listLevel: index % 3)
            }
            let formatting = DocumentFormatting(sourceText: source, paragraphs: paragraphs)
            let units = Array(source.utf16)
            let boundaries = (0...units.count).filter { $0 == units.count || !(0xDC00...0xDFFF).contains(units[$0]) }
            for start in boundaries {
                for end in boundaries where end >= start {
                    for replacement in replacements {
                        let range = NSRange(location: start, length: end - start)
                        let edit = try XCTUnwrap(FinalParagraphTextEdit(text: source, range: range, replacement: replacement,
                                                                      hasFinalAttributes: formatting.finalEmptyParagraph != nil))
                        let full = try formatting.replacingCharacters(in: range, with: replacement)
                        XCTAssertTrue(EditorTextIdentity.sameText(edit.text, full.sourceText))
                        XCTAssertEqual(edit.replacesWholeDocument, start == 0 && end == units.count)
                        if edit.canReuseFinalAttributes {
                            var expected = edit.hasEmptyFinalParagraph ? formatting.finalEmptyParagraph : nil
                            expected?.start = edit.text.utf16.count
                            XCTAssertEqual(full.finalEmptyParagraph, expected, "\(source.debugDescription), \(range), \(replacement.debugDescription)")
                            cases += 1
                        } else {
                            XCTAssertNil(formatting.finalEmptyParagraph)
                            XCTAssertNotNil(full.finalEmptyParagraph)
                        }
                    }
                }
            }
        }
        XCTAssertGreaterThan(cases, 500)
    }

    func testEditRejectsInvalidUTF16Ranges() {
        for range in [NSRange(location: -1, length: 1), NSRange(location: 0, length: -1),
                      NSRange(location: 3, length: 0), NSRange(location: 0, length: Int.max),
                      NSRange(location: 1, length: 0), NSRange(location: 0, length: 1)] {
            XCTAssertNil(FinalParagraphTextEdit(text: "😀", range: range, replacement: "a", hasFinalAttributes: false))
        }
    }
}

final class SyntaxOutlineTests: XCTestCase {
    private func token(_ id: Int, head: Int) -> SyntaxToken {
        .init(id: id, form: "Mot \(id)", lemma: "mot", upos: "NOUN", xpos: "_", features: "_", head: head, relation: "dep")
    }

    func testTraversalKeepsOrderingDepthAndExactHeads() {
        let tokens = [token(1, head: 2), token(2, head: 0), token(3, head: 2), token(4, head: 3), token(5, head: 99)]
        let rows = SyntaxOutline.rows(for: tokens)
        XCTAssertEqual(rows.map(\.id), [2, 1, 3, 4, 5])
        XCTAssertEqual(rows.map(\.depth), [0, 1, 1, 2, 0])
        XCTAssertEqual(rows.map { $0.head?.id }, [nil, 2, 2, 3, nil])
        XCTAssertEqual(rows.map(\.token), [tokens[1], tokens[0], tokens[2], tokens[3], tokens[4]])
    }

    func testCyclesAndDuplicateIDsStayBoundedAndKeepFirstOccurrence() {
        let tokens = [token(1, head: 2), token(2, head: 1), token(3, head: 3), token(2, head: 0)]
        let rows = SyntaxOutline.rows(for: tokens)
        XCTAssertEqual(rows.count, 3)
        XCTAssertEqual(Set(rows.map(\.id)), [1, 2, 3])
        XCTAssertEqual(rows.first { $0.id == 1 }?.head, tokens[1])
    }

    func testDeepChainUsesIterativeTraversal() {
        let tokens = (1...4_000).map { token($0, head: $0 - 1) }
        let rows = SyntaxOutline.rows(for: tokens)
        XCTAssertEqual(rows.map(\.id), Array(1...4_000))
        XCTAssertEqual(rows.last?.depth, 3_999)
        XCTAssertEqual(rows.last?.head?.id, 3_999)
    }
}
