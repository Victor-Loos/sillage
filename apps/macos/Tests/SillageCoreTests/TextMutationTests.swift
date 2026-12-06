import Foundation
import XCTest
import SillageCore

final class TextMutationTests: XCTestCase {
    private func issue(in text: String, matching word: String, replacement: String) -> WritingIssue {
        let range = (text as NSString).range(of: word)
        return WritingIssue(ruleID: "test", start: range.location, length: range.length,
                            message: "Correction", suggestions: [replacement])
    }

    func testFrenchAccentsEmojiAndUTF16Offsets() throws {
        let text = "😀 L’élève a acheter un café."
        let correction = issue(in: text, matching: "acheter", replacement: "acheté")
        XCTAssertEqual(correction.start, 13) // NSString offsets, not Character offsets.
        XCTAssertEqual(try TextMutation.applying(issue: correction, replacement: "acheté", to: text),
                       "😀 L’élève a acheté un café.")
        XCTAssertEqual(correction.nsRange, NSRange(location: 13, length: 7))
    }

    func testMultipleCorrectionsUseOriginalOffsetsDespiteChangingLengths() throws {
        let text = "👩🏽‍💻 Les eleves ont acheter des gateaux à Noël."
        let corrections = [issue(in: text, matching: "gateaux", replacement: "gâteaux délicieux"),
                           issue(in: text, matching: "eleves", replacement: "élèves"),
                           issue(in: text, matching: "acheter", replacement: "acheté")]
        XCTAssertEqual(try TextMutation.applyAll(issues: corrections, to: text),
                       "👩🏽‍💻 Les élèves ont acheté des gâteaux délicieux à Noël.")
        XCTAssertEqual(try TextMutation.applyAll([], to: text), text)
    }

    func testDecomposedAccentAndJoinedEmojiArePreserved() throws {
        let text = "L’e\u{301}lève 👨‍👩‍👧‍👦 écrit."
        let correction = issue(in: text, matching: "e\u{301}lève", replacement: "élève")
        XCTAssertEqual(try TextMutation.applying(issue: correction, replacement: "élève", to: text),
                       "L’élève 👨‍👩‍👧‍👦 écrit.")
        let emoji = issue(in: text, matching: "👨‍👩‍👧‍👦", replacement: "😀")
        XCTAssertEqual(try TextMutation.applying(issue: emoji, replacement: "😀", to: text),
                       "L’e\u{301}lève 😀 écrit.")
    }

    func testUTF16ScalarBoundariesNeedNotBeGraphemeBoundaries() throws {
        // NSRange can target a combining mark, and must not silently expand it.
        let text = "e\u{301}"
        XCTAssertEqual(try TextMutation.applyAll([
            TextReplacement(range: TextRange(start: 1, length: 1), replacement: "")
        ], to: text), "e")
    }

    func testInsertionsDeletionsAndAdjacentRanges() throws {
        XCTAssertEqual(try TextMutation.applyAll([
            TextReplacement(range: .init(start: 3, length: 0), replacement: " !"),
            TextReplacement(range: .init(start: 0, length: 1), replacement: "É"),
            TextReplacement(range: .init(start: 1, length: 2), replacement: "té")
        ], to: "ete"), "Été !")
        XCTAssertEqual(try TextMutation.applyAll([
            TextReplacement(range: .init(start: 0, length: 2), replacement: "")
        ], to: "😀"), "")
        XCTAssertEqual(try TextMutation.applyAll([
            TextReplacement(range: .init(start: 0, length: 0), replacement: "Bonjour")
        ], to: ""), "Bonjour")
    }

    func testInvalidOrOverflowingRangesThrow() {
        for range in [TextRange(start: -1, length: 1), TextRange(start: 0, length: -1),
                      TextRange(start: 4, length: 0), TextRange(start: 1, length: 3),
                      TextRange(start: Int.max, length: 1), TextRange(start: 1, length: Int.max),
                      TextRange(NSRange(location: NSNotFound, length: 0))] {
            XCTAssertThrowsError(try TextMutation.applyAll([TextReplacement(range: range, replacement: "")], to: "été")) {
                XCTAssertEqual($0 as? TextMutationError, .invalidRange(range))
            }
        }
    }

    func testCannotSplitEmojiSurrogatePair() {
        for range in [TextRange(start: 0, length: 1), TextRange(start: 1, length: 1),
                      TextRange(start: 1, length: 0)] {
            XCTAssertThrowsError(try TextMutation.applyAll([TextReplacement(range: range, replacement: "x")], to: "😀")) {
                XCTAssertEqual($0 as? TextMutationError, .invalidUTF16Boundary(range))
            }
        }
    }

    func testOverlapsAndAmbiguousInsertionsAreRejectedBeforeApplying() {
        for ranges in [[TextRange(start: 0, length: 3), .init(start: 2, length: 1)],
                       [TextRange(start: 0, length: 3), .init(start: 0, length: 0)],
                       [TextRange(start: 1, length: 0), .init(start: 1, length: 0)],
                       [TextRange(start: 0, length: 3), .init(start: 0, length: 3)]] {
            XCTAssertThrowsError(try TextMutation.applyAll(ranges.map { TextReplacement(range: $0, replacement: "x") }, to: "été")) {
                guard case .overlappingRanges = $0 as? TextMutationError else {
                    return XCTFail("Erreur inattendue : \($0)")
                }
            }
        }
    }

    func testMissingSuggestionIsExplicit() {
        let issue = WritingIssue(id: "sans-suggestion", ruleID: "test", start: 0, length: 1, message: "Test")
        XCTAssertThrowsError(try TextMutation.applyAll(issues: [issue], to: "a")) {
            XCTAssertEqual($0 as? TextMutationError, .missingSuggestion(issueID: "sans-suggestion"))
        }
    }
}
