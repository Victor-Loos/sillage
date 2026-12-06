import Foundation
import XCTest
import SillageCore
@testable import SillageApp

final class RichTextEditTests: XCTestCase {
    func testDeletingFirstOccurrenceKeepsSecondOccurrencesStyle() throws {
        let original = "non non"
        let formatting = DocumentFormatting(sourceText: original, spans: [
            .init(start: 0, length: 4, style: .init(bold: true)),
            .init(start: 4, length: 3, style: .init(italic: true))
        ])
        let edit = try RichTextEdit(text: original, formatting: formatting,
                                   range: NSRange(location: 0, length: 4), replacement: "")
        XCTAssertEqual(edit.text, "non")
        XCTAssertEqual(edit.formatting?.spans, [.init(start: 0, length: 3, style: .init(italic: true))])
    }

    func testReplacementRetainsStyleAtRequestedOccurrence() throws {
        let original = "aa"
        let formatting = DocumentFormatting(sourceText: original, spans: [
            .init(start: 0, length: 1, style: .init(bold: true)),
            .init(start: 1, length: 1, style: .init(italic: true))
        ])
        let edit = try RichTextEdit(text: original, formatting: formatting,
                                   range: NSRange(location: 0, length: 1), replacement: "aa")
        XCTAssertEqual(edit.text, "aaa")
        XCTAssertEqual(edit.formatting?.spans, [
            .init(start: 0, length: 2, style: .init(bold: true)),
            .init(start: 2, length: 1, style: .init(italic: true))
        ])
    }

    func testExactUnicodeEditPreservesUnchangedSuffix() throws {
        let original = "é 👩🏽‍💻"
        let suffixLength = original.utf16.count - 2
        let formatting = DocumentFormatting(sourceText: original, spans: [
            .init(start: 2, length: suffixLength, style: .init(underline: true))
        ])
        let edit = try RichTextEdit(text: original, formatting: formatting,
                                   range: NSRange(location: 0, length: 1), replacement: "e\u{301}")
        XCTAssertTrue(edit.text.utf16.elementsEqual("e\u{301} 👩🏽‍💻".utf16))
        XCTAssertEqual(edit.formatting?.spans, [.init(start: 3, length: suffixLength, style: .init(underline: true))])
        XCTAssertTrue(try XCTUnwrap(edit.formatting).matches(edit.text))
    }
}
