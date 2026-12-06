import Foundation
import XCTest
import SillageCore

final class AdvancedCoreOperationTests: XCTestCase {
    private func withFixture<T>(timeout: TimeInterval = 3,
                                _ body: (EngineClient, URL) async throws -> T) async throws -> T {
        let candidates = [ProcessInfo.processInfo.environment["SILLAGE_TEST_PYTHON"], "/usr/bin/python3", "/usr/local/bin/python3"]
        guard let python = candidates.compactMap({ $0 }).first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else {
            throw XCTSkip("Python 3 nécessaire aux tests JSONL.")
        }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("sillage-advanced-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let script = directory.appendingPathComponent("fixture.py")
        try Self.fixture.write(to: script, atomically: true, encoding: .utf8)
        let client = EngineClient(pythonURL: URL(fileURLWithPath: python), scriptURL: script,
                                  dataDirectory: directory, requestTimeout: timeout)
        do {
            let value = try await body(client, directory)
            await client.shutdown()
            return value
        } catch {
            await client.shutdown()
            throw error
        }
    }

    func testPublicModelsPreserveMissingFrequenciesAndHistoricalSourceMetadata() throws {
        let date = LexicalDateMention(label: "vers 1750", startYear: 1750, endYear: 1750,
                                     precision: "year", uncertain: true, role: "source_mention")
        let evidence = LexicalHistoryEvidence(kind: "citation", text: "Citation sourcée.", reference: "Référence publiée",
            sourceURL: "https://example.org/article", originalURL: "https://example.org/ouvrage", dates: [date], senseIndex: 2)
        let frequency = LexicalCorpusFrequency(word: "livre", lemma: "livre", partOfSpeech: "NOM", phonetic: "livR",
            booksPerMillion: 0, sourceURL: "https://example.org/lexique", license: "Licence corpus", scope: "Livres et sous-titres")
        let value = LexicalProfile(word: "livre", selectedEntryID: "livre-nom",
            choices: [LexicalProfileChoice(entryID: "livre-nom", word: "livre", partOfSpeech: "nom"),
                      LexicalProfileChoice(entryID: "livre-verbe", word: "livre", partOfSpeech: "verbe")],
            history: [evidence], meanings: [LexicalProfileMeaning(senseIndex: 2, definitions: ["Un sens."], registers: ["vieilli"])],
            frequencies: [frequency], source: "Sources distinctes", license: "Licences distinctes", scope: "Une seule notice")
        let decoded = try JSONDecoder().decode(LexicalProfile.self, from: JSONEncoder().encode(value))
        XCTAssertEqual(decoded, value)
        XCTAssertNil(decoded.frequencies[0].subtitlesPerMillion)
        XCTAssertEqual(decoded.frequencies[0].booksPerMillion, 0)
        XCTAssertTrue(decoded.history[0].dates[0].uncertain)
        XCTAssertEqual(decoded.history[0].senseIndex, 2)
        XCTAssertEqual(decoded.history[0].originalURL, "https://example.org/ouvrage")
        let search = ExplorerSearchResult(words: [], source: "Source", license: "Licence", scope: "Portée",
                                         available: false, truncated: false, totalEntries: 100)
        XCTAssertEqual(try JSONDecoder().decode(ExplorerSearchResult.self, from: JSONEncoder().encode(search)), search)
    }

    func testExplorerFilterTransportAndHomographSelectionRemainDistinct() async throws {
        try await withFixture { client, _ in
            var filters = ExplorerFilters()
            filters.partsOfSpeech = ["noun"]; filters.minBooksFrequency = 0
            filters.exactAccents = true; filters.hasCitation = false
            let result = try await client.exploreSearch(query: "livre", mode: "definitions", filters: filters, limit: 17)
            let params = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(result.scope.utf8)) as? [String: Any])
            XCTAssertEqual(params["query"] as? String, "livre")
            XCTAssertEqual(params["mode"] as? String, "definitions")
            XCTAssertEqual(params["limit"] as? Int, 17)
            let sentFilters = try XCTUnwrap(params["filters"] as? [String: Any])
            XCTAssertEqual(sentFilters["partsOfSpeech"] as? [String], ["noun"])
            XCTAssertEqual(sentFilters["minBooksFrequency"] as? Double, 0)
            XCTAssertEqual(sentFilters["hasCitation"] as? Bool, false)
            XCTAssertNil(sentFilters["maxBooksFrequency"])
            XCTAssertEqual(result.source, "Source explorateur")
            XCTAssertEqual(result.license, "Licence explorateur")
            XCTAssertEqual(result.totalEntries, 1234)
            let noun = try await client.lexicalProfile(word: "livre", entryID: "livre-nom", limit: 9)
            let verb = try await client.lexicalProfile(word: "livre", entryID: "livre-verbe")
            XCTAssertEqual(noun.selectedEntryID, "livre-nom")
            XCTAssertEqual(verb.selectedEntryID, "livre-verbe")
            XCTAssertEqual(noun.history[0].reference, "livre-nom")
            XCTAssertEqual(verb.history[0].reference, "livre-verbe")
            XCTAssertEqual(noun.scope, "Une notice ; limite 9")
        }
    }

    func testSyntaxTimeoutOverrideDoesNotChangeOtherRequestDefaults() async throws {
        try await withFixture(timeout: 0.2) { client, _ in
            let result = try await client.syntax(text: "slow", profile: .accurate, requestTimeout: 180)
            XCTAssertEqual(result.model, "accurate")
            do {
                _ = try await client.search(query: "slow")
                XCTFail("Le délai par défaut doit rester inchangé")
            } catch let error as EngineClientError {
                XCTAssertEqual(error, .timeout(seconds: 0.2))
            }
            do {
                _ = try await client.syntax(text: "slow", profile: .balanced, requestTimeout: 0.1)
                XCTFail("Le délai de la requête syntaxique doit être appliqué")
            } catch let error as EngineClientError {
                XCTAssertEqual(error, .timeout(seconds: 0.1))
            }
            // A recovery request also waits for the cancelled process to be
            // reaped. Give that cleanup its own budget; the 200 ms default
            // above must still time out slow ordinary requests.
            let recovered = try await client.syntax(text: "fast", requestTimeout: 5)
            XCTAssertEqual(recovered.model, SyntaxProfile.recommended.rawValue)
            let warmDefault = try await client.search(query: "fast")
            XCTAssertEqual(warmDefault.words.first, "fast")
        }
    }

    func testInvalidTimeoutsAndOversizedJSONFailBeforeProcessLaunchAndRecover() async throws {
        try await withFixture { client, directory in
            let launched = directory.appendingPathComponent("launched")
            for timeout in [0, -1, Double.nan, Double.infinity, 86_401] {
                do { _ = try await client.syntax(text: "fast", requestTimeout: timeout); XCTFail("Délai invalide accepté") }
                catch let error as EngineClientError {
                    guard case .transport = error else { throw error }
                }
                XCTAssertFalse(FileManager.default.fileExists(atPath: launched.path))
            }
            // UTF-8 bytes and JSON escapes count toward the JSONL limit.
            for query in [String(repeating: "😀", count: 500_000), String(repeating: "\n", count: 1_000_000)] {
                do { _ = try await client.search(query: query); XCTFail("Requête trop volumineuse acceptée") }
                catch let error as EngineClientError {
                    guard case .remote(let code, _) = error else { throw error }
                    XCTAssertEqual(code, "REQUEST_TOO_LARGE")
                }
                XCTAssertFalse(FileManager.default.fileExists(atPath: launched.path))
            }
            let before = try await client.search(query: "before")
            do { _ = try await client.lookup(word: String(repeating: "x", count: 2_000_000)); XCTFail("Requête trop volumineuse acceptée") }
            catch let error as EngineClientError {
                guard case .remote(let code, _) = error else { throw error }
                XCTAssertEqual(code, "REQUEST_TOO_LARGE")
            }
            let after = try await client.search(query: "after")
            XCTAssertEqual(before.words[1], after.words[1], "Une erreur de taille locale ne doit pas relancer le moteur")
        }
    }

    func testBadSyntaxResultsAreRejectedWithoutLosingTheTransport() async throws {
        try await withFixture { client, _ in
            let before = try await client.search(query: "before")
            for text in ["cycle", "bad-range"] {
                do { _ = try await client.syntax(text: text); XCTFail("Structure invalide acceptée") }
                catch let error as EngineClientError {
                    guard case .invalidResponse = error else { throw error }
                }
            }
            let after = try await client.search(query: "after")
            XCTAssertEqual(before.words[1], after.words[1])
        }
    }

    func testDOCXExportRequestValidationRunsBeforeLaunchingTheEngine() async throws {
        try await withFixture { client, directory in
            do {
                _ = try await client.exportDocument(path: directory.appendingPathComponent("large.docx").path,
                                                    text: String(repeating: "😀", count: 490_000))
                XCTFail("L’export volumineux doit être refusé avant le lancement du moteur")
            } catch let error as DocumentExportError {
                guard case .requestTooLarge = error else { throw error }
            }
            XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appendingPathComponent("launched").path))
            let recovered = try await client.search(query: "reprise")
            XCTAssertEqual(recovered.words.first, "reprise")
        }
    }

    func testCancelledSyntaxCannotPublishItsLateResponse() async throws {
        try await withFixture { client, directory in
            let request = Task { try await client.syntax(text: "slow", requestTimeout: 180) }
            let received = directory.appendingPathComponent("received")
            for _ in 0..<200 {
                if FileManager.default.fileExists(atPath: received.path) { break }
                try await Task.sleep(nanoseconds: 10_000_000)
            }
            XCTAssertTrue(FileManager.default.fileExists(atPath: received.path))
            request.cancel()
            do { _ = try await request.value; XCTFail("Analyse annulée acceptée") }
            catch is CancellationError { }
            let recovered = try await client.syntax(text: "fast", profile: .balanced)
            XCTAssertEqual(recovered.model, "balanced")
            XCTAssertTrue(recovered.sentences.isEmpty)
        }
    }

    private static let fixture = #"""
import json, os, pathlib, sys, time
root = pathlib.Path(sys.argv[sys.argv.index('--data-dir') + 1])
(root / 'launched').write_text(str(os.getpid()))
for line in sys.stdin:
    r = json.loads(line); p = r['params']; op = r['op']
    if p.get('text') == 'slow' or p.get('query') == 'slow':
        (root / 'received').write_text('yes')
        time.sleep(.5)
    if op == 'syntax':
        assert set(p) == {'text', 'profile'}
        result = dict(available=True, engine='fixture', model=p['profile'], sentences=[])
        if p['text'] in ('cycle', 'bad-range'):
            token = dict(id=1, form=p['text'], lemma='_', upos='X', xpos='_', features='_',
                         head=1 if p['text']=='cycle' else 0, relation='dep', start=0,
                         length=999 if p['text']=='bad-range' else len(p['text']))
            result['sentences'] = [dict(id=0, start=0, length=len(p['text']), text=p['text'], tokens=[token])]
    elif op == 'explore_search':
        result = dict(words=[p['query']], source='Source explorateur', license='Licence explorateur',
                      scope=json.dumps(p), available=True, truncated=True, totalEntries=1234)
    elif op == 'lexical_profile':
        eid=p.get('entryID')
        result = dict(word=p['word'], selectedEntryID=eid, choices=[], meanings=[], frequencies=[],
            history=[dict(kind='citation',text='Source',reference=eid or 'non sélectionné',sourceURL='https://example.org/article',dates=[])],
            source='Source histoire',license='Licence histoire',scope='Une notice ; limite '+str(p['limit']))
    elif op == 'search':
        result = dict(words=[p['query'], str(os.getpid())], totalEntries=1)
    else:
        raise AssertionError(op)
    print(json.dumps(dict(id=r['id'],result=result)),flush=True)
"""#
}
