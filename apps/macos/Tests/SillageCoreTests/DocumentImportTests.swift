import Foundation
import XCTest
import SillageCore
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif
#if os(macOS)
import AppKit
#endif

final class DocumentImportTests: XCTestCase, @unchecked Sendable {
    func testSourceReadBoundsRegularFilesBeforeDecodingAndNeverBlocksOnFIFO() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("sillage-source-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = directory.appendingPathComponent("source.html")
        let data = Data("e\u{301}😀".utf8)
        try data.write(to: source)
        XCTAssertEqual(try DocumentImportSource.read(source, maximumBytes: data.count), data)
        XCTAssertThrowsError(try DocumentImportSource.read(source, maximumBytes: data.count - 1))
        XCTAssertThrowsError(try DocumentImportSource.read(URL(string: "https://example.invalid/source.html")!))
        XCTAssertThrowsError(try DocumentImportSource.read(directory))
        let fifo = directory.appendingPathComponent("pipe.rtf")
        XCTAssertEqual(fifo.path.withCString { mkfifo($0, 0o600) }, 0)
        XCTAssertThrowsError(try DocumentImportSource.read(fifo))
        try Data().write(to: source)
        XCTAssertEqual(try DocumentImportSource.read(source, maximumBytes: 0), Data())
    }

    func testCodablePreservesUnicodeAndWarnings() throws {
        let value = DocumentImportResult(text: " e\u{301} 😀\t\n", format: "docx", warnings: ["Images ignorées."])
        let decoded = try JSONDecoder().decode(DocumentImportResult.self, from: JSONEncoder().encode(value))
        XCTAssertEqual(decoded, value)
        XCTAssertEqual(Array(decoded.text.utf16), Array(value.text.utf16))
        XCTAssertEqual(Set([value, decoded]).count, 1)
    }

    func testLegacyImportAndRichImportAreBothDecodable() throws {
        let old = Data(#"{"text":"é 😀","format":"docx","warnings":[]}"#.utf8)
        XCTAssertNil(try JSONDecoder().decode(DocumentImportResult.self, from: old).formatting)
        let text = "e\u{301} 😀"
        let rich = DocumentImportResult(text: text, format: "docx", warnings: [], formatting: .init(sourceText: text, spans: [.init(start: 0, length: 5, style: .init(italic: true))]))
        let restored = try JSONDecoder().decode(DocumentImportResult.self, from: JSONEncoder().encode(rich))
        XCTAssertEqual(restored, rich)
        XCTAssertTrue(try XCTUnwrap(restored.formatting).matches(text))
    }

    func testPlainAndMarkdownPreserveExactUTF8() throws {
        let text = "\n  e\u{301} 😀\t\r\n# titre & <texte>\n\n"
        for format in [DocumentExportFormat.plainText, .markdown] {
            XCTAssertEqual(try format.data(for: text), Data(text.utf8))
        }
    }

    func testHTMLIsEscapedInPreformattedTextAndDoesNotLoadResources() throws {
        let text = "\n<script src=\"https://example.invalid/x\">&'</script>\t😀\r\n\n"
        let html = try XCTUnwrap(String(data: try DocumentExportFormat.html.data(for: text), encoding: .utf8))
        XCTAssertTrue(html.contains("<pre><span>\n&lt;script src=&quot;https://example.invalid/x&quot;&gt;&amp;&#39;&lt;/script&gt;\t😀&#13;\n\n</span></pre>"))
        XCTAssertFalse(html.contains("<script"))
        XCTAssertFalse(html.contains("<link"))
        XCTAssertFalse(html.contains("<img"))
    }

    func testRTFEscapesControlSyntaxAndUsesSignedUTF16Surrogates() throws {
        let text = "é😀\\{}\t\n"
        let rtf = try XCTUnwrap(String(data: try DocumentExportFormat.rtf.data(for: text), encoding: .utf8))
        XCTAssertEqual(rtf, "{\\rtf1\\ansi\\ansicpg1252\\uc1 \\u233?\\u-10179?\\u-8704?\\\\\\{\\}\\tab \\par\n}")
        #if os(macOS)
        let restored = try NSAttributedString(data: try DocumentExportFormat.rtf.data(for: text), options: [.documentType: NSAttributedString.DocumentType.rtf], documentAttributes: nil)
        XCTAssertEqual(Array(restored.string.utf16), Array(text.utf16))
        #endif
    }

    func testActualBackendJSONLImportAndActionableErrorThenRecovery() async throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let python = try XCTUnwrap([ProcessInfo.processInfo.environment["SILLAGE_TEST_PYTHON"], "/usr/bin/python3", "/usr/local/bin/python3"].compactMap { $0 }.first { FileManager.default.isExecutableFile(atPath: $0) })
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("sillage-docx-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let document = directory.appendingPathComponent("Élève et cœur.docx")
        let generator = Process()
        generator.executableURL = URL(fileURLWithPath: python)
        generator.arguments = ["-c", #"""
import sys, zipfile
# Accents written with escapes: the Unicode normalization of this Swift source
# file must not decide whether the fixture holds composed or decomposed forms.
first = '<w:t>\u00c9l\u00e8ve e\u0301 \U0001F600</w:t><w:tab/><w:t>c\u0153ur</w:t>'
second = '<w:t>Deuxi\u00e8me.</w:t>'
xml = ('<w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:body>'
       '<w:p><w:r>' + first + '</w:r></w:p><w:p><w:r>' + second + '</w:r></w:p></w:body></w:document>')
with zipfile.ZipFile(sys.argv[1], 'w', zipfile.ZIP_DEFLATED) as archive:
    archive.writestr('word/document.xml', xml)
"""#, document.path]
        try generator.run()
        generator.waitUntilExit()
        XCTAssertEqual(generator.terminationStatus, 0)
        let client = EngineClient(pythonURL: URL(fileURLWithPath: python), scriptURL: root.appendingPathComponent("engine/sillage/server.py"), dataDirectory: directory)
        do {
            let first = try await client.importDocument(path: document.path)
            XCTAssertEqual(Array(first.text.utf16), Array("Élève e\u{301} 😀\tcœur\nDeuxième.".utf16))
            XCTAssertEqual(first.format, "docx")
            XCTAssertFalse(first.warnings.isEmpty)
            let exportedURL = directory.appendingPathComponent("Export enrichi.docx")
            let exported = try await client.exportDocument(path: exportedURL.path, text: first.text, formatting: first.formatting)
            XCTAssertEqual(exported.path, exportedURL.path)
            XCTAssertEqual(exported.format, "docx")
            let roundtrip = try await client.importDocument(path: exportedURL.path)
            XCTAssertEqual(Array(roundtrip.text.utf16), Array(first.text.utf16))
            XCTAssertEqual(roundtrip.formatting, first.formatting)
            do {
                _ = try await client.importDocument(path: directory.appendingPathComponent("absent.docx").path)
                XCTFail("Missing document accepted")
            } catch let error as EngineClientError {
                guard case .remote(_, let message) = error else { throw error }
                XCTAssertTrue(message.contains("DOCX"))
            }
            let recovered = try await client.importDocument(path: document.path)
            XCTAssertEqual(recovered, first)
            await client.shutdown()
        } catch {
            await client.shutdown()
            throw error
        }
    }
}
