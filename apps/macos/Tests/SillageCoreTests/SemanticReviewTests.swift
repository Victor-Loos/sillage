import Foundation
import XCTest
@testable import SillageCore

final class SemanticReviewTests: XCTestCase {
    func testEvidenceKeepsExactUTF16IncludingDecomposedAccents() throws {
        let source = "😀 Ele\u{0300}ve : elle lit."
        let quote = "Ele\u{0300}ve : elle lit."
        let item = SemanticObservation(id: "one", kind: .reference, quote: quote,
                                       start: 3, length: quote.utf16.count,
                                       explanation: "Un doute de référence.", question: "Qui lit ?")
        let report = SemanticReviewResult(observations: [item], model: "local.gguf", local: true, limitations: [])
        try report.validateEvidence(in: source)
        XCTAssertEqual(try JSONDecoder().decode(SemanticReviewResult.self, from: JSONEncoder().encode(report)), report)
        XCTAssertThrowsError(try report.validateEvidence(in: source.precomposedStringWithCanonicalMapping))
    }

    func testBadOffsetsSurrogatesQuotesAndClaimedCertaintyAreRejected() throws {
        let source = "😀 test"
        let good = SemanticObservation(id: "x", kind: .logic, quote: "test", start: 3, length: 4,
                                       explanation: "À vérifier", question: "Quel lien ?")
        var variants: [SemanticObservation] = []
        var value = good; value.start = -1; variants.append(value)
        value = good; value.length = Int.max; variants.append(value)
        value = good; value.quote = "fake"; variants.append(value)
        value = good; value.level = "certain"; variants.append(value)
        value = good; value.start = 1; value.length = 1; value.quote = "�"; variants.append(value)
        value = good; value.related = [SemanticEvidence(quote: "absent", start: 0, length: 2)]; variants.append(value)
        for item in variants {
            XCTAssertThrowsError(try SemanticReviewResult(observations: [item], model: "local", local: true, limitations: []).validateEvidence(in: source))
        }
    }

    func testJSONLClientOnlyAcceptsLocalEvidenceForSubmittedText() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let fixture = directory.appendingPathComponent("review.py")
        try #"""
import json,sys
for line in sys.stdin:
    r=json.loads(line);p=r['params'];assert r['op']=='review'
    assert set(p)<=set(['text','modelPath','runtimePath'])
    text=p['text'];quote='invented' if text=='bad-evidence' else text
    result=dict(observations=[dict(id='x',kind='logic',level='candidate',quote=quote,start=0,
        length=len(text.encode('utf-16-le'))//2,related=[],explanation='À relire',question='Quel lien ?')],
        model=p.get('modelPath','default'),local=text!='remote',limitations=['Probabiliste',json.dumps(p)])
    print(json.dumps(dict(id=r['id'],result=result)),flush=True)
"""#.write(to: fixture, atomically: true, encoding: .utf8)
        let client = EngineClient(pythonURL: URL(fileURLWithPath: "/usr/bin/python3"), scriptURL: fixture, dataDirectory: directory)
        do {
            let result = try await client.semanticReview(text: "😀 e\u{0301}", modelPath: "/local/model.gguf")
            XCTAssertEqual(result.model, "/local/model.gguf")
            XCTAssertTrue(result.local)
            let initialParams = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(try XCTUnwrap(result.limitations.last).utf8)) as? [String: String])
            XCTAssertNil(initialParams["runtimePath"])
            let runtime = "/local/runtime choisi 😀"
            let explicit = try await client.semanticReview(text: "Sens à relire", modelPath: "/local/model.gguf", runtimePath: runtime)
            let params = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(try XCTUnwrap(explicit.limitations.last).utf8)) as? [String: String])
            XCTAssertEqual(params["runtimePath"], runtime)
            XCTAssertEqual(params["modelPath"], "/local/model.gguf")
            XCTAssertEqual(params["text"], "Sens à relire")
            for bad in ["bad-evidence", "remote"] {
                do { _ = try await client.semanticReview(text: bad); XCTFail("Invalid report accepted") }
                catch let error as EngineClientError {
                    guard case .invalidResponse = error else { XCTFail("Wrong error: \(error)"); throw error }
                }
            }
            let recovered = try await client.semanticReview(text: "recovery")
            XCTAssertFalse(recovered.observations.isEmpty)
            await client.shutdown()
        } catch {
            await client.shutdown()
            throw error
        }
    }
}
