import Foundation
import XCTest
import SillageCore

final class SemanticEvidenceRegressionTests: XCTestCase {
    private func report(_ quote: String, start: Int = 0, related: [SemanticEvidence] = []) -> SemanticReviewResult {
        SemanticReviewResult(observations: [SemanticObservation(id: "proof", kind: .reference,
            quote: quote, start: start, length: quote.utf16.count, related: related,
            explanation: "Référence à vérifier.", question: "Qui est désigné ?")],
            model: "local.gguf", local: true, limitations: ["Hypothèses à vérifier."])
    }

    func testExactPartialClusterIsStillRejectedAndCompleteClusterIsAccepted() throws {
        // All ranges match exact UTF-16. A partial combining sequence is not
        // an acceptable substitute for the source's complete accent cluster.
        for source in ["e\u{0301}\u{0301}", "é\u{0301}"] {
            let partial = source.hasPrefix("é") && source.utf16.first == 0xE9 ? "é" : "e\u{0301}"
            XCTAssertThrowsError(try report(partial).validateEvidence(in: source))
            XCTAssertNoThrow(try report(source).validateEvidence(in: source))
        }
        XCTAssertThrowsError(try report("\u{0301}", start: 1).validateEvidence(in: "e\u{0301}"))
    }

    func testCanonicalAndOverlappingOccurrencesAreAmbiguous() throws {
        XCTAssertThrowsError(try report("é").validateEvidence(in: "é e\u{0301}"))
        XCTAssertThrowsError(try report("aa").validateEvidence(in: "aaa"))
        XCTAssertNoThrow(try report("aaa").validateEvidence(in: "aaa"))
    }

    func testRelatedEvidenceAndStableIdentitiesCannotRepeat() throws {
        let first = SemanticEvidence(quote: "Elle lit.", start: 0, length: 9)
        let other = SemanticEvidence(quote: "Marie écrit.", start: 10, length: 12)
        let source = "Elle lit. Marie écrit."
        XCTAssertNoThrow(try report(first.quote, related: [other]).validateEvidence(in: source))
        XCTAssertThrowsError(try report(first.quote, related: [first]).validateEvidence(in: source))
        XCTAssertThrowsError(try report(first.quote, related: [other, other]).validateEvidence(in: source))
        var repeated = report(first.quote)
        repeated.observations.append(repeated.observations[0])
        XCTAssertThrowsError(try repeated.validateEvidence(in: source))
        var empty = report(first.quote)
        empty.observations[0].question = "  "
        XCTAssertThrowsError(try empty.validateEvidence(in: source))
    }
}
