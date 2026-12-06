import Foundation
import XCTest
@testable import SillageApp

final class DocumentFileWriterTests: XCTestCase {
    func testCancelledWriteCannotFinishAfterNewerExport() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let destination = directory.appendingPathComponent("export.txt")
        let started = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0)
        let secondRequested = DispatchSemaphore(value: 0)
        let old = Data("Ancienne version".utf8), new = Data("Version récente 😀".utf8)
        let writer = DocumentFileWriter { data, url in
            if data == old {
                started.signal()
                guard release.wait(timeout: .now() + 5) == .success else { throw CocoaError(.fileWriteUnknown) }
            }
            try data.write(to: url, options: .atomic)
        }
        let first = Task { try await writer.write(old, to: destination) }
        let didStart = await Task.detached { started.wait(timeout: .now() + 5) == .success }.value
        XCTAssertTrue(didStart)
        first.cancel()
        let second = Task {
            secondRequested.signal()
            try await writer.write(new, to: destination)
        }
        let didRequest = await Task.detached { secondRequested.wait(timeout: .now() + 5) == .success }.value
        XCTAssertTrue(didRequest)
        release.signal()
        // The first write is already in progress, so cancellation cannot undo
        // its filesystem side effect. The second must commit after it.
        try await first.value
        try await second.value
        XCTAssertEqual(try Data(contentsOf: destination), new)
    }

    func testAlreadyCancelledExportDoesNotCreateAFile() async throws {
        let destination = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: destination) }
        let gate = DispatchSemaphore(value: 0)
        let writer = DocumentFileWriter()
        let task = Task {
            _ = await Task.detached { gate.wait(timeout: .now() + 5) }.value
            try await writer.write(Data("Annulée".utf8), to: destination)
        }
        task.cancel(); gate.signal()
        do { try await task.value; XCTFail("Une écriture annulée avant son début doit être rejetée") }
        catch is CancellationError { }
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
    }
}
