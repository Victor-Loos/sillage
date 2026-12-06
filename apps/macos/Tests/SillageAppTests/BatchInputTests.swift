import Foundation
import XCTest
import SillageCore
@testable import SillageApp
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

final class BatchInputTests: XCTestCase {
    private func withInput(_ body: (URL) throws -> Void) throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try body(directory.appendingPathComponent("texte.txt"))
    }

    func testBatchReadPreservesExactUTF8Text() throws {
        try withInput { url in
            let original = "cafe\u{301} 👩🏽‍💻\r\nDeuxième ligne.\n"
            try Data(original.utf8).write(to: url)
            XCTAssertEqual(Array(try BatchItem(url: url).readText().utf16), Array(original.utf16))
        }
    }

    func testBatchReadRejectsInvalidUTF8() throws {
        try withInput { url in
            try Data([0xFF, 0xFE, 0x00]).write(to: url)
            XCTAssertThrowsError(try BatchItem(url: url).readText()) { error in
                XCTAssertEqual((error as NSError).code, CocoaError.fileReadInapplicableStringEncoding.rawValue)
            }
        }
    }

    func testBatchReadRejectsOversizedFileBeforeLoading() throws {
        try withInput { url in
            XCTAssertTrue(FileManager.default.createFile(atPath: url.path, contents: nil))
            let handle = try FileHandle(forWritingTo: url)
            try handle.truncate(atOffset: 8 * 1024 * 1024 + 1)
            try handle.close()
            XCTAssertThrowsError(try BatchItem(url: url).readText()) { error in
                guard case DocumentSourceError.tooLarge = error else { return XCTFail("\(error)") }
            }
        }
    }

    func testBatchReadRejectsFileReplacedByFIFOAfterEnumeration() throws {
        try withInput { url in
            try Data("Texte initial".utf8).write(to: url)
            let item = BatchItem(url: url)
            try FileManager.default.removeItem(at: url)
            XCTAssertEqual(url.path.withCString { mkfifo($0, 0o600) }, 0)
            XCTAssertThrowsError(try item.readText()) { error in
                guard case DocumentSourceError.nonRegularFile = error else { return XCTFail("\(error)") }
            }
        }
    }
}
