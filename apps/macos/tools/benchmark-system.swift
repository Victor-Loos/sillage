// Compile with Sources/SillageCore/*.swift using -O -parse-as-library.
// Measures real portable APIs with synthetic documents and a JSONL fixture.
import Foundation

@main
struct SystemPerformanceBenchmark {
    static func main() async throws {
        let arguments = CommandLine.arguments
        let mode = arguments.dropFirst().first ?? "storage"
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("sillage-perf-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        var report: [String: Any] = ["mode": mode, "platform": ProcessInfo.processInfo.operatingSystemVersionString,
            "note": "Synthetic portable release benchmark; no AppKit, Metal, corpus, private documents or real model."]
        if mode == "storage" {
            let store = DocumentStore(directory: directory)
            let text = String(repeating: "L’élève e\u{301}crit 😀 une phrase.\n", count: 2_000)
            for index in 0..<20 { try await store.save(DocumentSnapshot(title: "Texte \(index)", text: text)) }
            var document = DocumentSnapshot(title: "Révision", text: text)
            try await store.save(document)
            var history = try await store.list()
            let legacy = arguments.contains("--legacy-history")
            let start = DispatchTime.now().uptimeNanoseconds
            for index in 0..<8 {
                document.text = text + "Révision \(index)"; document.updatedAt = Date()
                try await store.save(document)
                if legacy { history = try await store.list() }
                else {
                    history.removeAll { $0.id == document.id }
                    let insertion = history.firstIndex {
                        $0.updatedAt < document.updatedAt || ($0.updatedAt == document.updatedAt && $0.id.uuidString > document.id.uuidString)
                    } ?? history.endIndex
                    history.insert(document, at: insertion)
                }
            }
            report["elapsedMilliseconds"] = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
            report["strategy"] = legacy ? "full-history-reload" : "incremental-history-update"
            report["documents"] = 21; report["bytesPerDocument"] = text.utf8.count; report["writes"] = 8
            precondition(history.count == 21)
        } else if mode == "transport" {
            let candidates = [ProcessInfo.processInfo.environment["SILLAGE_TEST_PYTHON"], "/usr/bin/python3", "/usr/local/bin/python3"]
            guard let python = candidates.compactMap({ $0 }).first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else {
                throw NSError(domain: "SillageBenchmark", code: 1, userInfo: [NSLocalizedDescriptionKey: "Python 3 est nécessaire pour le runtime factice."])
            }
            let script = directory.appendingPathComponent("runtime.py")
            try #"""
import json, sys
for line in sys.stdin:
    request = json.loads(line)
    raw = json.dumps({'id': request['id'], 'result': {'words': ['é' * int(request['params']['query'])], 'totalEntries': 1}}, ensure_ascii=False).encode() + b'\n'
    for index in range(0, len(raw), 8192):
        sys.stdout.buffer.write(raw[index:index + 8192]); sys.stdout.buffer.flush()
"""#.write(to: script, atomically: true, encoding: .utf8)
            let client = EngineClient(pythonURL: URL(fileURLWithPath: python), scriptURL: script,
                                      dataDirectory: directory, requestTimeout: 30)
            do {
                _ = try await client.search(query: "64")
                var cases: [[String: Any]] = []
                for count in [131_072, 524_288] {
                    let start = DispatchTime.now().uptimeNanoseconds
                    for _ in 0..<3 {
                        let result = try await client.search(query: String(count))
                        precondition(result.words[0].utf8.count == count * 2)
                    }
                    cases.append(["payloadBytes": count * 2, "requests": 3, "chunkBytes": 8192,
                                  "elapsedMilliseconds": Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000])
                }
                report["cases"] = cases
                await client.shutdown()
            } catch { await client.shutdown(); throw error }
        } else {
            throw NSError(domain: "SillageBenchmark", code: 2, userInfo: [NSLocalizedDescriptionKey: "Choisissez storage ou transport."])
        }
        FileHandle.standardOutput.write(try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]))
        FileHandle.standardOutput.write(Data([10]))
    }
}
