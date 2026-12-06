import Foundation
import XCTest
import SillageCore

final class InspectionSourceTests: XCTestCase {
    func testSelectionKeepsSourceUnitsAndMapsRelativeEvidence() throws {
        let document = UUID(), text = "😀 e\u{0301}crit. Fin."
        let selection = TextRange(start: 3, length: 7)
        let source = try XCTUnwrap(InspectionSource(documentID: document, text: text, selection: selection))
        XCTAssertTrue(source.text.utf16.elementsEqual("e\u{0301}crit.".utf16))
        XCTAssertEqual(source.range, selection)
        XCTAssertEqual(source.sourceRange(for: TextRange(start: 0, length: 2)), TextRange(start: 3, length: 2))
        XCTAssertNil(source.sourceRange(for: TextRange(start: 0, length: Int.max)))
        XCTAssertNil(source.sourceRange(for: TextRange(start: -1, length: 1)))
        XCTAssertNil(source.sourceRange(for: TextRange(start: 7, length: 1)))
        XCTAssertNil(source.sourceRange(for: TextRange(start: 0, length: 0)))
    }

    func testFreshnessDetectsDocumentAndCanonicalOnlyTextChanges() throws {
        let document = UUID(), text = "e\u{0301}crit."
        let source = try XCTUnwrap(InspectionSource(documentID: document, text: text))
        XCTAssertTrue(source.isCurrent(documentID: document, text: text))
        XCTAssertFalse(source.isCurrent(documentID: UUID(), text: text))
        XCTAssertEqual(text, text.precomposedStringWithCanonicalMapping)
        XCTAssertFalse(source.isCurrent(documentID: document, text: text.precomposedStringWithCanonicalMapping))
        XCTAssertFalse(source.isCurrent(documentID: document, text: text + " "))
    }

    func testInvalidSelectionsNeverSplitSurrogatesOrOverflow() throws {
        let document = UUID(), text = "😀 texte"
        for range in [TextRange(start: 1, length: 1), TextRange(start: 0, length: 1),
                      TextRange(start: Int.max, length: Int.max), TextRange(start: 0, length: Int.max),
                      TextRange(start: -1, length: 1), TextRange(start: 0, length: 0)] {
            XCTAssertNil(InspectionSource(documentID: document, text: text, selection: range))
        }
        let source = try XCTUnwrap(InspectionSource(documentID: document, text: text))
        XCTAssertNil(source.sourceRange(for: TextRange(start: 1, length: 1)))
        XCTAssertNil(source.sourceRange(for: TextRange(start: 0, length: 1)))
        XCTAssertEqual(source.sourceRange(for: TextRange(start: 0, length: 2)), TextRange(start: 0, length: 2))
        XCTAssertNil(InspectionSource(documentID: document, text: ""))
        XCTAssertNil(InspectionSource(documentID: document, text: " \n\t"))
    }
}
