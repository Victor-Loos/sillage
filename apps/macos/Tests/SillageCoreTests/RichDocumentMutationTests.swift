import Foundation
import XCTest
import SillageCore

final class RichDocumentMutationTests: XCTestCase {
    func testEveryScalarSafeEditPreservesTheStyleOfEachSurvivingUnit() throws {
        let source = "e\u{301}😀ab\ncd\n"
        let units = Array(source.utf16)
        let formatting = DocumentFormatting(sourceText: source, spans: [
            .init(start: 0, length: 2, style: .init(bold: true)),
            .init(start: 2, length: 2, style: .init(italic: true)),
            .init(start: 5, length: 3, style: .init(underline: true))
        ])
        func styles(_ value: DocumentFormatting) -> [DocumentTextStyle?] {
            var result = Array<DocumentTextStyle?>(repeating: nil, count: value.sourceText.utf16.count)
            for span in value.spans {
                for index in span.start..<span.start + span.length { result[index] = span.style }
            }
            return result
        }
        let originalStyles = styles(formatting)
        let boundaries = (0...units.count).filter { $0 == units.count || !(0xDC00...0xDFFF).contains(units[$0]) }
        for start in boundaries {
            for end in boundaries where end >= start {
                for replacement in ["", "X", "é", "e\u{301}", "👩🏽‍💻", "\n", "x\r\ny"] {
                    let result: DocumentFormatting
                    do { result = try formatting.replacingCharacters(in: NSRange(location: start, length: end - start), with: replacement) }
                    catch {
                        XCTFail("Édition refusée : \(start):\(end), \(replacement.debugDescription), \(error)")
                        throw error
                    }
                    var inherited = start < originalStyles.count ? originalStyles[start] : nil
                    if inherited == nil, start == end, start > 0 { inherited = originalStyles[start - 1] }
                    let expected = Array(originalStyles[..<start])
                        + Array(repeating: inherited, count: replacement.utf16.count)
                        + Array(originalStyles[end...])
                    XCTAssertEqual(styles(result), expected, "\(start):\(end), \(replacement.debugDescription)")
                    XCTAssertEqual(Array(result.sourceText.utf16), Array(units[..<start]) + Array(replacement.utf16) + Array(units[end...]))
                    XCTAssertNoThrow(try result.validated(for: result.sourceText))
                }
            }
        }
    }

    func testSparseParagraphValidationKeepsOrderingAndTheEmptyFinalParagraph() throws {
        let text = "a\n\n😀\n"
        let first = DocumentParagraph(start: 0, length: 2, alignment: .left)
        let later = DocumentParagraph(start: 3, length: 3, alignment: .right)
        let final = DocumentParagraph(start: 6, length: 0, alignment: .center)
        XCTAssertNoThrow(try DocumentFormatting(sourceText: text, paragraphs: [first, later, final]).validated(for: text))
        for paragraphs in [[later, first], [first, later, final, final],
                           [.init(start: 1, length: 1)], [.init(start: 3, length: 0)]] {
            XCTAssertThrowsError(try DocumentFormatting(sourceText: text, paragraphs: paragraphs).validated(for: text))
        }
    }

    func testBulkEditsMatchSequentialEditsIncludingParagraphChanges() throws {
        let text = "e\u{301}😀ab\ncd\n"
        let units = Array(text.utf16)
        let spans: [DocumentStyleSpan] = [
            .init(start: 0, length: 2, style: .init(bold: true)),
            .init(start: 2, length: 2, style: .init(italic: true)),
            .init(start: 5, length: 3, style: .init(underline: true))
        ]
        let boundaries = (0...units.count).filter { $0 == units.count || !(0xDC00...0xDFFF).contains(units[$0]) }
        let layouts: [[DocumentParagraph]] = [[], [.init(start: 7, length: 3, alignment: .right)],
            [.init(start: 0, length: 7, headingLevel: 2), .init(start: 7, length: 3, alignment: .right),
             .init(start: 10, length: 0, headingLevel: 3, listKind: .ordered, listLevel: 2)]]
        for paragraphs in layouts {
            let formatting = DocumentFormatting(sourceText: text, spans: spans, paragraphs: paragraphs)
            XCTAssertEqual(try formatting.replacingAll([]), formatting)
            for first in boundaries {
                for end in boundaries where end >= first {
                    for second in boundaries where second >= end && second > first {
                        for pair in [("", "X"), ("XYZ", ""), ("é", "e\u{301}"), ("👩🏽‍💻", "!"), ("\n", "x\r\ny")] {
                            let edits = [TextReplacement(range: .init(start: first, length: end - first), replacement: pair.0),
                                         TextReplacement(range: .init(start: second, length: 0), replacement: pair.1)]
                            var expected = formatting
                            for edit in edits.reversed() {
                                expected = try expected.replacingCharacters(in: NSRange(location: edit.range.start, length: edit.range.length), with: edit.replacement)
                            }
                            XCTAssertEqual(try formatting.replacingAll(edits), expected, "\(first):\(end), \(second), \(pair)")
                        }
                    }
                }
            }
            XCTAssertThrowsError(try formatting.replacingAll([
                .init(range: .init(start: 0, length: 2), replacement: "x"),
                .init(range: .init(start: 1, length: 1), replacement: "y")]))
        }
    }
}
