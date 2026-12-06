import Foundation
import XCTest
import SillageCore

final class LocalEngineClientsTests: XCTestCase, @unchecked Sendable {
    func testLongAnalysesDoNotBlockInteractiveOrBatchWorkersAndAllWorkersShutDown() async throws {
        let candidates = [ProcessInfo.processInfo.environment["SILLAGE_TEST_PYTHON"], "/usr/bin/python3", "/usr/local/bin/python3"]
        guard let python = candidates.compactMap({ $0 }).first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else {
            throw XCTSkip("Python 3 nécessaire aux tests JSONL.")
        }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("sillage-workers-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let script = directory.appendingPathComponent("fixture.py")
        try Self.fixture.write(to: script, atomically: true, encoding: .utf8)
        let clients = LocalEngineClients(pythonURL: URL(fileURLWithPath: python), scriptURL: script, dataDirectory: directory)
        do {
            let syntax = Task { try await clients.syntax.syntax(text: "Texte.") }
            let rewrite = Task { try await clients.generative.rewrite(text: "Texte.", mode: "clarity") }
            try await waitForMarker("syntax-started", in: directory)
            try await waitForMarker("rewrite-started", in: directory)

            let interactive = try await clients.interactive.search(query: "mot")
            let batch = try await clients.batch.search(query: "lot")
            let syntaxPID = try String(contentsOf: directory.appendingPathComponent("syntax-started"), encoding: .utf8)
            let rewritePID = try String(contentsOf: directory.appendingPathComponent("rewrite-started"), encoding: .utf8)
            XCTAssertEqual(Set([interactive.words[0], batch.words[0], syntaxPID, rewritePID]).count, 4)
            XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appendingPathComponent("syntax-finished").path))
            XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appendingPathComponent("rewrite-finished").path))

            try Data().write(to: directory.appendingPathComponent("release"))
            _ = try await syntax.value
            _ = try await rewrite.value
            await clients.shutdown()
            for client in [clients.interactive, clients.syntax, clients.generative, clients.batch] {
                do { _ = try await client.search(query: "après arrêt"); XCTFail("Chaque client doit être arrêté") }
                catch let error as EngineClientError { XCTAssertEqual(error, .shutDown) }
            }
        } catch {
            await clients.shutdown()
            throw error
        }
    }

    private func waitForMarker(_ name: String, in directory: URL) async throws {
        for _ in 0..<300 {
            if FileManager.default.fileExists(atPath: directory.appendingPathComponent(name).path) { return }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        throw EngineClientError.transport("Le worker n’a pas démarré : \(name)")
    }

    private static let fixture = #"""
import json, os, pathlib, signal, sys, time
if hasattr(signal, 'pthread_sigmask'):
    signal.pthread_sigmask(signal.SIG_UNBLOCK, {signal.SIGTERM})
root = pathlib.Path(sys.argv[sys.argv.index('--data-dir') + 1])
for line in sys.stdin:
    request = json.loads(line)
    op = request['op']
    if op in ('syntax', 'rewrite'):
        (root / (op + '-started')).write_text(str(os.getpid()))
        deadline = time.monotonic() + 5
        while not (root / 'release').exists() and time.monotonic() < deadline:
            time.sleep(.01)
        (root / (op + '-finished')).write_text('done')
    if op == 'syntax':
        result = dict(available=False, engine='fixture', sentences=[])
    elif op == 'rewrite':
        result = dict(text='Texte.', model='fixture', local=True)
    else:
        result = dict(words=[str(os.getpid())], totalEntries=0)
    print(json.dumps(dict(id=request['id'], result=result)), flush=True)
"""#
}
