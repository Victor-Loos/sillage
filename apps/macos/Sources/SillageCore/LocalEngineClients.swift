import Foundation

/// Dedicated lazy workers keep long analyses and folder reviews out of the
/// interactive JSONL queue. Rewrite and semantic review share one generative
/// worker so they cannot load two GGUF models at once.
public struct LocalEngineClients: Sendable {
    public let interactive: EngineClient
    public let syntax: EngineClient
    public let generative: EngineClient
    public let batch: EngineClient

    public init(pythonURL: URL, scriptURL: URL, dataDirectory: URL) {
        interactive = EngineClient(pythonURL: pythonURL, scriptURL: scriptURL, dataDirectory: dataDirectory, requestTimeout: 60)
        syntax = EngineClient(pythonURL: pythonURL, scriptURL: scriptURL, dataDirectory: dataDirectory, requestTimeout: 180)
        generative = EngineClient(pythonURL: pythonURL, scriptURL: scriptURL, dataDirectory: dataDirectory, requestTimeout: 360)
        batch = EngineClient(pythonURL: pythonURL, scriptURL: scriptURL, dataDirectory: dataDirectory, requestTimeout: 60)
    }

    public func shutdown() async {
        await withTaskGroup(of: Void.self) { group in
            for client in [interactive, syntax, generative, batch] {
                group.addTask { await client.shutdown() }
            }
        }
    }
}
