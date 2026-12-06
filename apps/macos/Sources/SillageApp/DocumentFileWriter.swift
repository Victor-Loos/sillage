import Foundation

/// An atomic write cannot be recalled once Foundation has started it. Keep
/// writes ordered even when the UI cancels its interest in an older export.
/// This actor also keeps disk I/O off the main actor.
actor DocumentFileWriter {
    static let shared = DocumentFileWriter()
    private let writeData: @Sendable (Data, URL) throws -> Void

    init(writeData: @escaping @Sendable (Data, URL) throws -> Void = {
        try $0.write(to: $1, options: .atomic)
    }) {
        self.writeData = writeData
    }

    func write(_ data: Data, to destination: URL) throws {
        try Task.checkCancellation()
        // No suspension between checking cancellation and finishing the write:
        // a subsequent export cannot overtake one already touching the file.
        try writeData(data, destination)
    }
}
