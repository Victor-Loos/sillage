import Foundation
import XCTest
import SillageCore

final class SyntaxValidationTests: XCTestCase {
    private func token(_ id: Int, head: Int, start: Int? = nil, length: Int? = nil, form: String = "mot") -> SyntaxToken {
        SyntaxToken(id: id, form: form, lemma: "mot", upos: "NOUN", xpos: "_", features: "_",
                    head: head, relation: head == 0 ? "root" : "dep", start: start, length: length)
    }

    private func result(_ tokens: [SyntaxToken], text: String = "😀 e\u{0301}crit.") -> SyntaxResult {
        SyntaxResult(available: true, engine: "fixture", sentences: [
            SyntaxSentence(id: 0, start: 0, length: text.utf16.count, text: text, tokens: tokens)
        ])
    }

    func testAlignedAndUnalignedExpandedTokensAreSupported() throws {
        let source = "😀 e\u{0301}crit."
        let value = result([token(1, head: 2, start: 0, length: 2, form: "😀"), token(2, head: 0), token(3, head: 2, start: 3, length: 2, form: "e\u{0301}")])
        XCTAssertNoThrow(try value.validateStructure(in: source))
        let decoded = try JSONDecoder().decode(SyntaxResult.self, from: JSONEncoder().encode(value))
        XCTAssertNil(decoded.sentences[0].tokens[1].range)
        XCTAssertThrowsError(try value.validateStructure(in: source.precomposedStringWithCanonicalMapping))
    }

    func testBadHeadsCyclesAndDuplicateIDsAreRejected() throws {
        for tokens in [[token(1, head: 1)], [token(1, head: 2), token(2, head: 1)],
                       [token(1, head: 99)], [token(1, head: -1)], [token(0, head: 0)],
                       [token(1, head: 0), token(1, head: 0)]] {
            XCTAssertThrowsError(try result(tokens).validateStructure(in: "😀 e\u{0301}crit."))
        }
        let crossSentence = SyntaxResult(available: true, engine: "fixture", sentences: [
            SyntaxSentence(id: 0, start: 0, length: 1, text: "a", tokens: [token(1, head: 2)]),
            SyntaxSentence(id: 1, start: 2, length: 1, text: "b", tokens: [token(2, head: 0)])
        ])
        XCTAssertThrowsError(try crossSentence.validateStructure(in: "a b"))
    }

    func testBoundsOptionalPairsAndSentenceLocalRangesAreChecked() throws {
        let source = "😀 e\u{0301}crit."
        for bad in [token(1, head: 0, start: 0), token(1, head: 0, length: 1),
                    token(1, head: 0, start: -1, length: 1), token(1, head: 0, start: Int.max, length: 1),
                    token(1, head: 0, start: 0, length: Int.max), token(1, head: 0, start: 0, length: 1),
                    token(1, head: 0, start: 1, length: 1), token(1, head: 0, start: 3, length: 0)] {
            XCTAssertThrowsError(try result([bad]).validateStructure(in: source))
        }
        var value = result([token(1, head: 0)])
        value.sentences[0] = SyntaxSentence(id: 0, start: 3, length: 7, text: "e\u{0301}crit.",
                                          tokens: [token(1, head: 0, start: 0, length: 2)])
        XCTAssertThrowsError(try value.validateStructure(in: source))
        value = result([]); value.sentences[0].length = Int.max
        XCTAssertThrowsError(try value.validateStructure(in: source))
        value = result([]); value.available = false
        XCTAssertThrowsError(try value.validateStructure(in: source))
        XCTAssertNoThrow(try SyntaxResult(available: false, engine: "missing").validateStructure(in: source))
    }

    func testLargeAcyclicChainIsIterativeAndTokenAndSentenceLimitsAreEnforced() throws {
        let tokens = (1...4_000).map { token($0, head: $0 == 4_000 ? 0 : $0 + 1) }
        XCTAssertNoThrow(try result(tokens, text: "a").validateStructure(in: "a"))
        XCTAssertThrowsError(try result(tokens + [token(4_001, head: 0)], text: "a").validateStructure(in: "a"))
        let sentences = (0..<513).map { SyntaxSentence(id: $0, start: 0, length: 1, text: "a") }
        XCTAssertThrowsError(try SyntaxResult(available: true, engine: "fixture", sentences: sentences).validateStructure(in: "a"))
        var duplicates = result([], text: "a"); duplicates.sentences += duplicates.sentences
        XCTAssertThrowsError(try duplicates.validateStructure(in: "a"))
    }

    func testProfileNamesAndM1Recommendation() {
        XCTAssertEqual(SyntaxProfile.allCases.map(\.rawValue), ["accurate", "balanced"])
        XCTAssertEqual(SyntaxProfile.balanced.label, "Équilibré")
        #if os(macOS) && arch(arm64)
        XCTAssertEqual(SyntaxProfile.recommended, .accurate)
        #else
        XCTAssertEqual(SyntaxProfile.recommended, .balanced)
        #endif
    }
}
