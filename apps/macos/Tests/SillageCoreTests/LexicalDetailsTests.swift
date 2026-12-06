import Foundation
import XCTest
import SillageCore

final class LexicalDetailsTests: XCTestCase, @unchecked Sendable {
    func testUnicodeProvenanceAndTypedRelationsRoundTrip() throws {
        let data = Data(#"""
        {"word":"écrire","families":[{"word":"réécrire","relation":"derived"}],
        "citations":[{"text":"J’écris à cœur ouvert. 😀","reference":"Auteur, Œuvre (1901)","sourceURL":"https://example.org/œuvre","entryWord":"écrire"}],
        "cooccurrences":[{"word":"lettre","count":3,"examples":["écrire une lettre"]}],
        "source":"Wiktionnaire","license":"CC BY-SA 4.0","scope":"Exemples de l’article sélectionné","message":"Couverture partielle"}
        """#.utf8)
        let value = try JSONDecoder().decode(LexicalDetails.self, from: data)
        XCTAssertEqual(value.families, [LexicalFamily(word: "réécrire", relation: "derived")])
        XCTAssertEqual(value.citations.first?.text, "J’écris à cœur ouvert. 😀")
        XCTAssertEqual(value.citations.first?.sourceURL, "https://example.org/œuvre")
        XCTAssertEqual(value.cooccurrences.first?.count, 3)
        XCTAssertEqual(value.cooccurrences.first?.examples, ["écrire une lettre"])
        XCTAssertEqual(value.scope, "Exemples de l’article sélectionné")
        XCTAssertEqual(try JSONDecoder().decode(LexicalDetails.self, from: JSONEncoder().encode(value)), value)
        XCTAssertEqual(Set([value, value]).count, 1)
    }

    func testEmptyCoverageAndAbsentOptionalFieldsArePreserved() throws {
        let value = try JSONDecoder().decode(LexicalDetails.self, from: Data(#"{"word":"inconnu","families":[],"citations":[],"cooccurrences":[],"source":"Corpus","license":"Libre","scope":"Article absent"}"#.utf8))
        XCTAssertTrue(value.families.isEmpty)
        XCTAssertTrue(value.citations.isEmpty)
        XCTAssertTrue(value.cooccurrences.isEmpty)
        XCTAssertNil(value.message)
        let citation = try JSONDecoder().decode(LexicalCitation.self, from: Data(#"{"text":"Texte","reference":"Livre","entryWord":"mot"}"#.utf8))
        XCTAssertNil(citation.sourceURL)
        // Missing required provenance/counts must fail rather than become invented defaults.
        XCTAssertThrowsError(try JSONDecoder().decode(LexicalCooccurrence.self, from: Data(#"{"word":"lettre","examples":[]}"#.utf8)))
        XCTAssertThrowsError(try JSONDecoder().decode(LexicalDetails.self, from: Data(#"{"word":"mot","families":[],"citations":[],"cooccurrences":[]}"#.utf8)))
    }

    func testClientOperationArticleSelectionDefaultsAndSearchModeStrings() async throws {
        try await withFixture { client in
            let defaults = try await client.lexicalDetails(word: "écrire")
            XCTAssertEqual(defaults.word, "écrire")
            XCTAssertEqual(defaults.scope, "entryID absent; limit 60")
            XCTAssertEqual(defaults.source, "Fixture JSONL")
            let selected = try await client.lexicalDetails(word: "cœur", entryID: "cœur-nom-2", limit: 7)
            XCTAssertEqual(selected.scope, "cœur-nom-2; limit 7")
            XCTAssertEqual(selected.families.first?.relation, "derived")
            XCTAssertEqual(selected.citations.first?.entryWord, "cœur")
            XCTAssertEqual(selected.cooccurrences.first?.count, 2)
            for mode in ["exact", "suffix", "pattern", "anagram_wildcard"] {
                let result = try await client.search(query: "é?r*", mode: mode, limit: 17)
                XCTAssertEqual(result.words, ["é?r*", mode, "17"])
            }
            do {
                _ = try await client.lexicalDetails(word: "error")
                XCTFail("Engine errors must remain visible")
            } catch let error as EngineClientError {
                XCTAssertEqual(error, .remote(code: "unavailable", message: "Corpus absent"))
            }
            do {
                _ = try await client.lexicalDetails(word: "malformed")
                XCTFail("Invalid lexical data must be rejected")
            } catch let error as EngineClientError {
                guard case .invalidResponse = error else { return XCTFail("Unexpected error: \(error)") }
            }
        }
    }

    func testRealBackendLexicalDetailsWithCapturedArticleID() async throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let script = root.appendingPathComponent("engine/sillage/server.py")
        guard FileManager.default.fileExists(atPath: script.path) else { throw XCTSkip("Backend absent") }
        let python = try XCTUnwrap([ProcessInfo.processInfo.environment["SILLAGE_TEST_PYTHON"], "/opt/homebrew/bin/python3", "/usr/local/bin/python3", "/usr/bin/python3"]
            .compactMap { $0 }.first { FileManager.default.isExecutableFile(atPath: $0) })
        let client = EngineClient(pythonURL: URL(fileURLWithPath: python), scriptURL: script,
                                  dataDirectory: root.appendingPathComponent("resources"))
        do {
            let lookup = try await client.lookup(word: "écrire")
            let entry = lookup.entries.first
            let result = try await client.lexicalDetails(word: entry?.word ?? "écrire", entryID: entry?.id)
            XCTAssertEqual(result.word, entry?.word ?? "écrire")
            XCTAssertFalse(result.scope.isEmpty)
            XCTAssertFalse(result.source.isEmpty)
            XCTAssertFalse(result.license.isEmpty)
            XCTAssertTrue(result.cooccurrences.allSatisfy { $0.count > 0 && !$0.examples.isEmpty })
            let absent = try await client.lexicalDetails(word: "zzzintrouvablesillagezzz", entryID: "absent")
            XCTAssertTrue(absent.families.isEmpty)
            XCTAssertTrue(absent.citations.isEmpty)
            XCTAssertTrue(absent.cooccurrences.isEmpty)
            XCTAssertNotNil(absent.message)
            await client.shutdown()
        } catch {
            await client.shutdown()
            throw error
        }
    }

    private func withFixture(_ body: (EngineClient) async throws -> Void) async throws {
        let python = ["/usr/bin/python3", "/usr/local/bin/python3"].first { FileManager.default.isExecutableFile(atPath: $0) }
        let pythonPath = try XCTUnwrap(python)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("sillage-lexical-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let script = directory.appendingPathComponent("fixture.py")
        try Self.fixture.write(to: script, atomically: true, encoding: .utf8)
        let client = EngineClient(pythonURL: URL(fileURLWithPath: pythonPath), scriptURL: script, dataDirectory: directory)
        do {
            try await body(client)
            await client.shutdown()
        } catch {
            await client.shutdown()
            throw error
        }
    }

    private static let fixture = #"""
import json, sys
for line in sys.stdin:
    request = json.loads(line)
    p = request['params']
    op = request['op']
    if op == 'search':
        result = dict(words=[p['query'], p['mode'], str(p['limit'])], totalEntries=1)
    else:
        assert op == 'lexical_details'
        assert set(p) <= {'word', 'entryID', 'limit'}
        if p['word'] == 'error':
            print(json.dumps(dict(id=request['id'], error=dict(code='unavailable', message='Corpus absent'))), flush=True)
            continue
        if p['word'] == 'malformed':
            result = dict(word='malformed')
        else:
            result = dict(word=p['word'], families=[dict(word='réécrire', relation='derived')],
                citations=[dict(text='Une citation.', reference='Livre', entryWord=p['word'])],
                cooccurrences=[dict(word='lettre', count=2, examples=['Une lettre.'])],
                source='Fixture JSONL', license='Test',
                scope=str(p.get('entryID', 'entryID absent')) + '; limit ' + str(p['limit']))
    print(json.dumps(dict(id=request['id'], result=result)), flush=True)
"""#
}
