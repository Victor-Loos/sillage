import Foundation
import XCTest
import SillageCore
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

final class EngineClientTests: XCTestCase, @unchecked Sendable {
    private func pythonURL() throws -> URL {
        let candidates = [ProcessInfo.processInfo.environment["SILLAGE_TEST_PYTHON"], "/usr/bin/python3", "/usr/local/bin/python3"]
        guard let path = candidates.compactMap({ $0 }).first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else {
            throw XCTSkip("Python 3 est nécessaire aux tests de processus JSONL.")
        }
        return URL(fileURLWithPath: path)
    }

    private func withFixture<T>(timeout: TimeInterval = 3, maximumResponseBytes: Int = 16 * 1_024 * 1_024,
                                _ body: (EngineClient, URL) async throws -> T) async throws -> T {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("sillage-engine-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let script = directory.appendingPathComponent("fixture.py")
        try Self.fixture.write(to: script, atomically: true, encoding: .utf8)
        let client = EngineClient(pythonURL: try pythonURL(), scriptURL: script, dataDirectory: directory,
                                  requestTimeout: timeout, maximumResponseBytes: maximumResponseBytes)
        do {
            let value = try await body(client, directory)
            await client.shutdown()
            return value
        } catch {
            await client.shutdown()
            throw error
        }
    }

    func testPersistentProcessAllOperationsAndContractParameters() async throws {
        try await withFixture { client, directory in
            let first = try await client.status()
            let second = try await client.status()
            XCTAssertEqual(first.engine.name, second.engine.name) // PID remains identical.
            XCTAssertEqual(first.lexicon.path, directory.path)
            let text = "😀 L’élève écrit.\nUn café à Noël."
            let options = AnalysisOptions(reform1990: true, checkStyle: false, checkTypography: false,
                                          ignoredWords: ["Élodie"], ignoredRules: ["accord"])
            let analysis = try await client.analyze(text: text, options: options)
            XCTAssertEqual(analysis.statistics.characters, text.utf16.count)
            XCTAssertEqual(analysis.engine.message, "Élodie|accord|True|False|False")
            let lookup = try await client.lookup(word: "élève")
            XCTAssertEqual(lookup.entries[0].word, "élève")
            XCTAssertEqual(lookup.entries[0].license, "CC BY-SA 4.0")
            let search = try await client.search(query: "cœur", mode: "contains", limit: 7)
            XCTAssertEqual(search.words, ["cœur", "contains", "7"])
            let defaultSearch = try await client.search(query: "été")
            XCTAssertEqual(defaultSearch.words, ["été", "prefix", "30"])
            let conjugation = try await client.conjugate(verb: "écrire")
            XCTAssertEqual(conjugation.tables[0].forms[0].form, "écris")
            let guides = try await client.guides(query: "accord")
            XCTAssertEqual(guides.articles[0].title, "accord")
            let allGuides = try await client.guides()
            XCTAssertEqual(allGuides.articles[0].title, "Tous les guides")
            let rewrite = try await client.rewrite(text: text, mode: "formal", modelPath: "/local/français.gguf")
            XCTAssertEqual(rewrite.text, text)
            XCTAssertEqual(rewrite.model, "/local/français.gguf")
            XCTAssertTrue(rewrite.local)
            let last = try await client.status()
            XCTAssertEqual(first.engine.name, last.engine.name)
        }
    }

    func testConcurrentRequestsAreSerializedAndMatched() async throws {
        try await withFixture { client, _ in
            let words = try await withThrowingTaskGroup(of: String.self) { group in
                for index in 0..<20 {
                    group.addTask { try await client.search(query: "élève-\(index)").words[0] }
                }
                var words: [String] = []
                for try await word in group { words.append(word) }
                return words
            }
            XCTAssertEqual(Set(words), Set((0..<20).map { "élève-\($0)" }))
        }
    }

    func testRewriteSendsTheCurrentRuntimeChoiceOnThePersistentConnection() async throws {
        try await withFixture { client, _ in
            let before = try await client.status()
            for runtime in [nil, "/local/Premier runtime", "/local/Autre runtime 😀", nil] as [String?] {
                let result = try await client.rewrite(text: "runtime-parameters", mode: "polish",
                                                      modelPath: "/local/modèle.gguf", runtimePath: runtime)
                let params = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(result.text.utf8)) as? [String: String])
                XCTAssertEqual(params["runtimePath"], runtime)
                XCTAssertEqual(params["modelPath"], "/local/modèle.gguf")
                XCTAssertEqual(params["mode"], "polish")
                XCTAssertEqual(params["text"], "runtime-parameters")
            }
            let after = try await client.status()
            XCTAssertEqual(before.engine.name, after.engine.name)
        }
    }

    func testFragmentedUTF8AndLargeStderrCannotBlockResponse() async throws {
        try await withFixture { client, _ in
            let fragmented = try await client.search(query: "fragment")
            XCTAssertEqual(fragmented.words, ["élève 😀", "cœur"])
            let noisy = try await client.search(query: "stderr-flood")
            XCTAssertEqual(noisy.words, ["réponse après stderr"])
        }
    }

    func testLargeFragmentedFrameAndExactByteBudgetPreserveUnicode() async throws {
        // A single JSON frame spans many pipe reads. Its final LF must not
        // count toward the configured byte budget, including at exact equality.
        try await withFixture(timeout: 10, maximumResponseBytes: 1_048_576) { client, _ in
            let result = try await client.search(query: "large-fragment")
            XCTAssertEqual(result.words, [String(repeating: "e\u{301} 😀", count: 100_000)])
            let boundary = try await client.search(query: "exact-budget")
            XCTAssertEqual(boundary.words, ["limite exacte 😀"])
            let next = try await client.search(query: "après-grande-réponse")
            XCTAssertEqual(next.words.first, "après-grande-réponse")
        }
    }

    func testReplacementWorkerWaitsForCancelledWorkerToFinishCleanup() async throws {
        try await withFixture { client, directory in
            let active = Task { try await client.search(query: "slow-retirement") }
            try await waitForMarker(directory.appendingPathComponent("retiring-worker"))
            active.cancel()
            do { _ = try await active.value; XCTFail("La requête annulée doit échouer") }
            catch is CancellationError { }
            _ = try await client.status()
            XCTAssertTrue(FileManager.default.fileExists(atPath: directory.appendingPathComponent("retirement-cleanup").path))
            XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appendingPathComponent("startup-overlap").path))
        }
    }

    func testMismatchedOrMissingIDIsRejectedAndConnectionRestarts() async throws {
        try await withFixture { client, _ in
            for query in ["wrong-id", "missing-id"] {
                do {
                    _ = try await client.search(query: query)
                    XCTFail("Une réponse sans identifiant correspondant doit échouer")
                } catch let error as EngineClientError {
                    guard case .mismatchedResponseID(let expected, let received) = error else {
                        return XCTFail("Erreur inattendue : \(error)")
                    }
                    XCTAssertNotEqual(expected, received)
                }
                let result = try await client.search(query: "reprise")
                XCTAssertEqual(result.words[0], "reprise")
            }
        }
    }

    func testMalformedJSONAndAmbiguousEnvelopesAreRejected() async throws {
        try await withFixture { client, _ in
            for query in ["bad-json", "both-fields", "neither-field", "null-error"] {
                do {
                    _ = try await client.search(query: query)
                    XCTFail("Réponse invalide acceptée : \(query)")
                } catch let error as EngineClientError {
                    guard case .invalidResponse = error else { return XCTFail("Erreur inattendue : \(error)") }
                }
                _ = try await client.status()
            }
        }
    }

    func testMalformedResultAndExplicitRemoteErrorDoNotLoseFollowingResponse() async throws {
        try await withFixture { client, _ in
            do {
                _ = try await client.search(query: "bad-result")
                XCTFail("Un result non conforme doit échouer")
            } catch let error as EngineClientError {
                guard case .invalidResponse = error else { return XCTFail("Erreur inattendue : \(error)") }
            }
            do {
                _ = try await client.search(query: "remote-error")
                XCTFail("L’erreur du moteur doit être remontée")
            } catch let error as EngineClientError {
                XCTAssertEqual(error, .remote(code: "absent", message: "Modèle local absent."))
            }
            let result = try await client.search(query: "après-erreur")
            XCTAssertEqual(result.words[0], "après-erreur")
        }
    }

    func testEOFAndTruncatedResponseFailPromptlyAndRestart() async throws {
        try await withFixture { client, _ in
            for query in ["eof", "truncated"] {
                do {
                    _ = try await client.search(query: query)
                    XCTFail("Une réponse tronquée doit échouer")
                } catch let error as EngineClientError {
                    switch error {
                    case .unexpectedEOF, .invalidResponse: break
                    default: XCTFail("Erreur inattendue : \(error)")
                    }
                }
                _ = try await client.status()
            }
        }
    }

    func testFinalValidResponseWithoutNewlineIsDeliveredBeforeEOF() async throws {
        try await withFixture { client, _ in
            let result = try await client.search(query: "final-no-newline")
            XCTAssertEqual(result.words, ["dernière réponse"])
        }
    }

    func testTimeoutStopsHungProcessAndNextRequestRestarts() async throws {
        try await withFixture(timeout: 0.25) { client, _ in
            let before = try await client.status()
            let start = ContinuousClock.now
            do {
                _ = try await client.search(query: "hang")
                XCTFail("Une requête bloquée doit expirer")
            } catch let error as EngineClientError {
                XCTAssertEqual(error, .timeout(seconds: 0.25))
            }
            XCTAssertLessThan(start.duration(to: .now), .seconds(2))
            let after = try await client.status()
            XCTAssertNotEqual(before.engine.name, after.engine.name)
        }
    }

    func testTimeoutAlsoInterruptsBlockedPipeWriteAndUncooperativeChild() async throws {
        try await withFixture(timeout: 0.25) { client, directory in
            try Data().write(to: directory.appendingPathComponent("block-input"))
            let start = ContinuousClock.now
            do {
                _ = try await client.analyze(text: String(repeating: "é", count: 500_000))
                XCTFail("L’écriture bloquée doit expirer")
            } catch let error as EngineClientError {
                XCTAssertEqual(error, .timeout(seconds: 0.25))
            }
            XCTAssertLessThan(start.duration(to: .now), .seconds(2))
            let pidText = try String(contentsOf: directory.appendingPathComponent("child-pid"), encoding: .utf8)
            let pid = try XCTUnwrap(Int32(pidText))
            try await waitForExit(pid)
            try FileManager.default.removeItem(at: directory.appendingPathComponent("block-input"))
            _ = try await client.status()
        }
    }

    func testBrokenStdinDoesNotRaiseSIGPIPEInApplication() async throws {
        try await withFixture { client, directory in
            try Data().write(to: directory.appendingPathComponent("closed-input"))
            do {
                _ = try await client.analyze(text: String(repeating: "x", count: 1_000_000))
                XCTFail("Le pipe stdin fermé doit échouer")
            } catch let error as EngineClientError {
                guard case .transport = error else { return XCTFail("Erreur inattendue : \(error)") }
            }
        }
    }

    func testOversizedResponseHasBoundedMemoryAndFails() async throws {
        try await withFixture(maximumResponseBytes: 1_024) { client, _ in
            do {
                _ = try await client.search(query: "huge-response")
                XCTFail("Réponse trop longue acceptée")
            } catch let error as EngineClientError {
                guard case .invalidResponse = error else { return XCTFail("Erreur inattendue : \(error)") }
            }
        }
    }

    func testCancellationAndShutdownResumePendingRequests() async throws {
        try await withFixture { client, directory in
            let request = Task { try await client.search(query: "hang") }
            try await waitForMarker(directory.appendingPathComponent("request-received"))
            request.cancel()
            do { _ = try await request.value; XCTFail("Une requête annulée ne doit pas réussir") }
            catch is CancellationError { }
            let result = try await client.search(query: "reprise")
            XCTAssertEqual(result.words[0], "reprise")
            try FileManager.default.removeItem(at: directory.appendingPathComponent("request-received"))
            let pending = Task { try await client.search(query: "hang") }
            try await waitForMarker(directory.appendingPathComponent("request-received"))
            await client.shutdown()
            do { _ = try await pending.value; XCTFail("shutdown doit terminer la requête") }
            catch let error as EngineClientError { XCTAssertEqual(error, .shutDown) }
            do { _ = try await client.status(); XCTFail("shutdown est définitif") }
            catch let error as EngineClientError { XCTAssertEqual(error, .shutDown) }
        }
    }

    func testShutdownAllowsWorkerToCleanUpDescendants() async throws {
        try await withFixture { client, directory in
            let pending = Task { try await client.search(query: "graceful-termination") }
            try await waitForMarker(directory.appendingPathComponent("request-received"))
            await client.shutdown()
            do { _ = try await pending.value; XCTFail("La requête doit être interrompue") }
            catch let error as EngineClientError { XCTAssertEqual(error, .shutDown) }
            try await waitForMarker(directory.appendingPathComponent("cleanup-completed"))
        }
    }

    func testCancellingQueuedRequestDoesNotCancelActiveRequest() async throws {
        try await withFixture { client, directory in
            let active = Task { try await client.search(query: "slow") }
            try await waitForMarker(directory.appendingPathComponent("request-received"))
            let queued = Task { try await client.search(query: "queued") }
            try await Task.sleep(nanoseconds: 30_000_000)
            queued.cancel()
            do { _ = try await queued.value; XCTFail("La requête en attente doit être annulée") }
            catch is CancellationError { }
            let completed = try await active.value
            XCTAssertEqual(completed.words[0], "slow")
            _ = try await client.status()
        }
    }

    func testCancellingActiveRequestPreservesUnsentRequestsFromOtherCallers() async throws {
        try await withFixture { client, directory in
            let active = Task { try await client.search(query: "hang") }
            try await waitForMarker(directory.appendingPathComponent("request-received"))
            let queued = Task { try await client.search(query: "autre-appelant") }
            try await Task.sleep(nanoseconds: 30_000_000)
            active.cancel()
            do { _ = try await active.value; XCTFail("La requête active doit être annulée") }
            catch is CancellationError { }
            let result = try await queued.value
            XCTAssertEqual(result.words[0], "autre-appelant")
        }
    }

    @MainActor
    func testMainActorRemainsResponsiveWhileEngineIsHung() async throws {
        try await withFixture(timeout: 0.25) { client, _ in
            let request = Task { try await client.search(query: "hang") }
            let start = ContinuousClock.now
            try await Task.sleep(nanoseconds: 20_000_000)
            XCTAssertLessThan(start.duration(to: .now), .milliseconds(200))
            do { _ = try await request.value; XCTFail("La requête doit expirer") }
            catch let error as EngineClientError { XCTAssertEqual(error, .timeout(seconds: 0.25)) }
        }
    }

    func testLaunchFailureIsAnErrorAndRewriteMustRemainLocal() async throws {
        let invalid = EngineClient(pythonURL: URL(fileURLWithPath: "/does-not-exist/python3"),
                                   scriptURL: URL(fileURLWithPath: "/does-not-exist/server.py"),
                                   dataDirectory: FileManager.default.temporaryDirectory)
        do { _ = try await invalid.status(); XCTFail("L’exécutable absent doit échouer") }
        catch let error as EngineClientError {
            guard case .launchFailed = error else { return XCTFail("Erreur inattendue : \(error)") }
        }
        await invalid.shutdown()
        try await withFixture { client, _ in
            do {
                _ = try await client.rewrite(text: "Bonjour", mode: "cloud")
                XCTFail("Une réponse déclarée distante doit être refusée")
            } catch let error as EngineClientError {
                guard case .invalidResponse = error else { return XCTFail("Erreur inattendue : \(error)") }
            }
        }
    }

    func testRealBackendProtocolAndFrenchUnicodeRanges() async throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let script = root.appendingPathComponent("engine/sillage/server.py")
        guard FileManager.default.fileExists(atPath: script.path) else { throw XCTSkip("Le moteur est encore en cours d’implémentation.") }
        let client = EngineClient(pythonURL: try pythonURL(), scriptURL: script, dataDirectory: root.appendingPathComponent("resources"))
        do {
            let text = "😀 Les petit chats sont noir. J’ai acheter des pomme."
            let result = try await client.analyze(text: text)
            let status = try await client.status()
            XCTAssertEqual(result.engine.available, status.engine.available)
            if result.engine.available {
                XCTAssertTrue(result.issues.contains { $0.category == .grammar })
            }
            for issue in result.issues {
                XCTAssertNoThrow(try TextMutation.applying(issue: issue, replacement: issue.suggestions.first ?? "", to: text))
                XCTAssertGreaterThanOrEqual(issue.start, 3, "Les détections après l’emoji doivent utiliser les offsets UTF-16")
            }
            let guides = try await client.guides()
            XCTAssertFalse(guides.articles.isEmpty)
            _ = try await client.lookup(word: "élève")
            _ = try await client.search(query: "éco")
            _ = try await client.conjugate(verb: "écrire")
            await client.shutdown()
        } catch {
            await client.shutdown()
            throw error
        }
    }

    private func waitForMarker(_ url: URL) async throws {
        for _ in 0..<200 {
            if FileManager.default.fileExists(atPath: url.path) { return }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTFail("Le processus de test n’a pas reçu sa requête")
    }

    private func waitForExit(_ pid: Int32) async throws {
        for _ in 0..<300 {
            if kill(pid, 0) < 0 && errno == ESRCH { return }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTFail("Le processus arrêté ne doit pas survivre au timeout")
    }

    private static let fixture = #"""
import json, os, pathlib, signal, sys, time

assert '--stdio' in sys.argv
if hasattr(signal, 'pthread_sigmask'):
    # Match lifecycle.install_shutdown_handlers in the real worker. Foundation
    # may inherit SIGTERM blocked into Process on this Linux test host.
    signal.pthread_sigmask(signal.SIG_UNBLOCK, {signal.SIGTERM})
data_dir = pathlib.Path(sys.argv[sys.argv.index('--data-dir') + 1])
if (data_dir / 'retiring-worker').exists() and not (data_dir / 'retirement-cleanup').exists():
    (data_dir / 'startup-overlap').write_text('overlap')
if (data_dir / 'block-input').exists():
    signal.signal(signal.SIGTERM, signal.SIG_IGN)
    (data_dir / 'child-pid').write_text(str(os.getpid()))
    time.sleep(60)
if (data_dir / 'closed-input').exists():
    os.close(0)
    time.sleep(10)

def engine(message=None):
    return dict(name='fixture-' + str(os.getpid()), version='1', available=True, message=message)

def emit(response, newline=True):
    raw = json.dumps(response, ensure_ascii=False).encode('utf-8')
    sys.stdout.buffer.write(raw + (b'\n' if newline else b''))
    sys.stdout.buffer.flush()

for line in sys.stdin:
    request = json.loads(line)
    rid, op, p = request['id'], request['op'], request['params']
    q = p.get('query', '')
    if q == 'slow-retirement':
        def finish_retirement(signum, frame):
            time.sleep(.2)
            (data_dir / 'retirement-cleanup').write_text('clean')
            sys.exit(0)
        signal.signal(signal.SIGTERM, finish_retirement)
        signal.pthread_sigmask(signal.SIG_UNBLOCK, {signal.SIGTERM})
        (data_dir / 'retiring-worker').write_text('ready')
        time.sleep(60)
    if q == 'large-fragment':
        raw = json.dumps(dict(id=rid, result=dict(words=['e\u0301 😀' * 100000], totalEntries=1)), ensure_ascii=False).encode() + b'\n'
        for i in range(0, len(raw), 8191):
            sys.stdout.buffer.write(raw[i:i+8191]); sys.stdout.buffer.flush()
        continue
    if q == 'exact-budget':
        raw = json.dumps(dict(id=rid, result=dict(words=['limite exacte 😀'], totalEntries=1)), ensure_ascii=False).encode()
        sys.stdout.buffer.write(raw + b' ' * (1048576 - len(raw)) + b'\n'); sys.stdout.buffer.flush()
        continue
    if q == 'graceful-termination':
        def cleanup(signum, frame):
            (data_dir / 'cleanup-completed').write_text('clean')
            sys.exit(0)
        signal.signal(signal.SIGTERM, cleanup)
        signal.pthread_sigmask(signal.SIG_UNBLOCK, {signal.SIGTERM})
        (data_dir / 'request-received').write_text('ready')
        time.sleep(60)
    if q in ('hang', 'slow'):
        (data_dir / 'request-received').write_text('ready')
        time.sleep(60 if q == 'hang' else .25)
    if q == 'eof':
        sys.stderr.write('Arrêt volontaire\n')
        sys.stderr.flush()
        sys.exit(0)
    if q == 'truncated':
        sys.stdout.write('{"id":')
        sys.stdout.flush()
        sys.exit(0)
    if q == 'bad-json':
        sys.stdout.write('pas du JSON\n'); sys.stdout.flush(); continue
    if q == 'wrong-id':
        emit(dict(id='autre-id', result=dict(words=[], totalEntries=0))); continue
    if q == 'missing-id':
        emit(dict(result=dict(words=[], totalEntries=0))); continue
    if q == 'both-fields':
        emit(dict(id=rid, result={}, error=dict(code='x', message='x'))); continue
    if q == 'neither-field':
        emit(dict(id=rid)); continue
    if q == 'null-error':
        emit(dict(id=rid, error=None)); continue
    if q == 'bad-result':
        emit(dict(id=rid, result=dict(words=42, totalEntries=0))); continue
    if q == 'remote-error':
        emit(dict(id=rid, error=dict(code='absent', message='Modèle local absent.'))); continue
    if q == 'huge-response':
        emit(dict(id=rid, result=dict(words=['x' * 20000], totalEntries=1))); continue
    if q == 'fragment':
        raw = json.dumps(dict(id=rid, result=dict(words=['élève 😀', 'cœur'], totalEntries=2)), ensure_ascii=False).encode() + b'\n'
        for i in range(0, len(raw), 3):
            sys.stdout.buffer.write(raw[i:i+3]); sys.stdout.buffer.flush(); time.sleep(.001)
        continue
    if q == 'stderr-flood':
        sys.stderr.write('é' * 200000); sys.stderr.flush()
        emit(dict(id=rid, result=dict(words=['réponse après stderr'], totalEntries=1))); continue
    if q == 'final-no-newline':
        emit(dict(id=rid, result=dict(words=['dernière réponse'], totalEntries=1)), newline=False)
        sys.exit(0)
    if op == 'status':
        result = dict(engine=engine(), lexicon=dict(entries=1, path=str(data_dir), source='Test'), rewrite=dict(available=False, model=None, message='Local'))
    elif op == 'analyze':
        o = p['options']
        assert o['language'] == 'fr'
        message = '|'.join([','.join(o['ignoredWords']), ','.join(o['ignoredRules']), str(o['reform1990']), str(o['checkStyle']), str(o['checkTypography'])])
        stats = dict(characters=len(p['text'].encode('utf-16-le')) // 2, charactersWithoutSpaces=0, words=0, sentences=0, paragraphs=0, readingMinutes=0., averageSentenceLength=0., readability=0., uniqueWords=0, lexicalDiversity=0.)
        result = dict(issues=[], statistics=stats, repetitions=[], engine=engine(message))
    elif op == 'search':
        result = dict(words=[q, p['mode'], str(p['limit'])], totalEntries=1)
    elif op == 'lookup':
        entry = dict(id=p['word'], word=p['word'], partOfSpeech='nom', gender=None, pronunciation=None, definitions=['Définition française.'], examples=[], synonyms=[], antonyms=[], etymology=None, related=[], forms=[], source='Wiktionnaire', sourceURL=None, license='CC BY-SA 4.0')
        result = dict(entries=[entry], source='Wiktionnaire', totalEntries=1)
    elif op == 'conjugate':
        result = dict(verb=p['verb'], tables=[dict(mood='Indicatif', tense='Présent', forms=[dict(pronoun='j’', form='écris')])], source='Test')
    elif op == 'guides':
        article = dict(id='accord', title=q or 'Tous les guides', category='Grammaire', summary='Résumé', body='Article original.', examples=[])
        result = dict(articles=[article])
    elif op == 'rewrite':
        result = dict(text=json.dumps(p) if p['text']=='runtime-parameters' else p['text'], model=p.get('modelPath', 'local.gguf'), local=p['mode'] != 'cloud')
    else:
        raise AssertionError('Unknown operation: ' + op)
    emit(dict(id=rid, result=result))
"""#
}
