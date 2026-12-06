import Foundation
import XCTest
import SillageCore
#if os(macOS)
import AppKit
#endif

final class CoreAuditRegressionTests: XCTestCase {
    func testColorMustMatchTheWholeHexadecimalValue() throws {
        for color in ["#123456\n", "#123456\r", "#123456\r\n", "#123456\u{2028}"] {
            let formatting = DocumentFormatting(sourceText: "x", spans: [
                .init(start: 0, length: 1, style: .init(foregroundColor: color))
            ])
            XCTAssertThrowsError(try formatting.validated(for: "x"), color.debugDescription)
            XCTAssertThrowsError(try DocumentExportRequest(path: "/tmp/a.docx", text: "x", formatting: formatting).validate())
        }
        XCTAssertNoThrow(try DocumentFormatting(sourceText: "x", spans: [
            .init(start: 0, length: 1, style: .init(foregroundColor: "#aB09Ef"))
        ]).validated(for: "x"))
    }

    func testAlignedSyntaxTokenMustMatchExactSourceUnits() throws {
        let source = "😀 e\u{301}crit."
        func result(form: String, start: Int?, length: Int?) -> SyntaxResult {
            SyntaxResult(available: true, engine: "fixture", sentences: [
                SyntaxSentence(id: 0, start: 0, length: source.utf16.count, text: source, tokens: [
                    SyntaxToken(id: 1, form: form, lemma: "_", upos: "X", xpos: "_", features: "_",
                                head: 0, relation: "root", start: start, length: length)
                ])
            ])
        }
        XCTAssertNoThrow(try result(form: "😀", start: 0, length: 2).validateStructure(in: source))
        XCTAssertNoThrow(try result(form: "e\u{301}", start: 3, length: 2).validateStructure(in: source))
        XCTAssertNoThrow(try result(form: "expanded", start: nil, length: nil).validateStructure(in: source))
        XCTAssertThrowsError(try result(form: "ab", start: 0, length: 2).validateStructure(in: source))
        XCTAssertThrowsError(try result(form: "é", start: 3, length: 2).validateStructure(in: source))
    }

    func testSyntaxSentencesCannotRepeatOrOverlapSourceRanges() throws {
        let source = "aaa"
        let first = SyntaxSentence(id: 0, start: 0, length: 2, text: "aa")
        for next in [SyntaxSentence(id: 1, start: 0, length: 2, text: "aa"),
                     SyntaxSentence(id: 1, start: 1, length: 2, text: "aa")] {
            XCTAssertThrowsError(try SyntaxResult(available: true, engine: "fixture", sentences: [first, next]).validateStructure(in: source))
        }
        let adjacent = [SyntaxSentence(id: 0, start: 0, length: 1, text: "a"),
                        SyntaxSentence(id: 1, start: 1, length: 2, text: "aa")]
        XCTAssertNoThrow(try SyntaxResult(available: true, engine: "fixture", sentences: adjacent).validateStructure(in: source))
    }

    func testSnapshotEqualityKeepsDistinctUTF16RevisionsDistinct() {
        let first = DocumentSnapshot(text: "e\u{301}", updatedAt: Date(timeIntervalSince1970: 0))
        var second = first
        second.text = "é"
        XCTAssertNotEqual(first, second)
        XCTAssertEqual(Set([first, second]).count, 2)
    }

    func testAPIConfigurationKeepsDistinctEndpointAndModelSpellingsDistinct() throws {
        let first = APIConfiguration(baseURL: "https://example.test/e\u{301}", model: "model")
        let second = APIConfiguration(baseURL: "https://example.test/é", model: "model")
        XCTAssertNotEqual(try first.endpoint().absoluteString, try second.endpoint().absoluteString)
        XCTAssertNotEqual(first, second)
        XCTAssertEqual(Set([first, second]).count, 2)
        XCTAssertNotEqual(APIConfiguration(model: "e\u{301}"), APIConfiguration(model: "é"))
    }

    #if os(macOS)
    @MainActor
    func testHTMLCollapsesWhitespaceAcrossInlineNodesAndIgnoresMarkerComments() throws {
        let html = Data("<html><body><!-- data-sillage-document=\"1\" --><p>A <b> B</b></p><p>C</p></body></html>".utf8)
        XCTAssertEqual(try RichHTMLDocumentImport.attributed(from: html).string, "A B\nC")
        let actual = Data("<html><body><div data-sillage-document='1'><div data-sillage-paragraph='1'> A\n\n</div></div></body></html>".utf8)
        XCTAssertEqual(try RichHTMLDocumentImport.attributed(from: actual).string, " A\n\n")
    }

    @MainActor
    func testHTMLPreservesExplicitTrailingBreaksAndPreformattedText() throws {
        for text in ["A\n", "\n A\t\r\n\n", "e\u{301} 😀\n"] {
            let html = try DocumentExportFormat.html.data(for: text)
            XCTAssertEqual(Array(try RichHTMLDocumentImport.attributed(from: html).string.utf16), Array(text.utf16))
        }
        let html = Data("<html><body><p>A<br></p></body></html>".utf8)
        XCTAssertEqual(try RichHTMLDocumentImport.attributed(from: html).string, "A\n")
    }
    #endif
}
