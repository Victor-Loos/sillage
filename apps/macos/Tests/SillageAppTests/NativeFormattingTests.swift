#if os(macOS)
import AppKit
import SwiftUI
import XCTest
import SillageCore
@testable import SillageApp

final class NativeFormattingTests: XCTestCase {
    @MainActor
    private func fixture(selection: NSRange, text: String = "Bonjour", formatting: DocumentFormatting? = nil,
                         capture: @escaping (DocumentFormatting) -> Void = { _ in }) -> (DocumentTextView, NativeTextEditor.Coordinator, UUID) {
        _ = NSApplication.shared
        let document = UUID()
        let editor = DocumentTextView(frame: NSRect(x: 0, y: 0, width: 400, height: 200))
        editor.isRichText = true
        editor.allowsUndo = true
        editor.textStorage?.setAttributedString(RichTextCodec.attributed(text: text, formatting: formatting))
        editor.setSelectedRange(selection)
        editor.typingAttributes = RichTextCodec.base()
        editor.restoreFinalParagraph(formatting: formatting)
        let parent = NativeTextEditor(
            text: .constant(text), formatting: formatting, formattingRequest: .constant(nil),
            updateFormatting: { _, _, value in capture(value) }, selection: .constant(selection), selectionRequest: .constant(nil),
            documentID: document, isCurrentDocument: { $0 == document }, isActive: true,
            issues: [], selectedIssueID: nil, fontSize: 16, inspectionRanges: [], lookup: {},
            selectIssue: { _ in }, applySuggestion: { _, _ in }, ignoreIssue: { _ in }, showGuide: { _ in })
        return (editor, parent.makeCoordinator(), document)
    }

    @MainActor
    func testAnnotationCacheInvalidatesForEditsSelectionAndInspection() {
        let (editor, coordinator, _) = fixture(selection: NSRange(location: 0, length: 0), text: "😀e\u{301}")
        let scalar = WritingIssue(ruleID: "mark", start: 3, length: 1, message: "Marque combinante")
        let halfSurrogate = WritingIssue(ruleID: "invalid", start: 1, length: 1, message: "Invalide")
        coordinator.parent.issues = [scalar, halfSurrogate]
        let valid = coordinator.currentIssues(in: editor, matchesSource: true)
        XCTAssertEqual(valid, [scalar])
        var revised = scalar
        revised.suggestions = ["é"]
        coordinator.parent.issues = [revised, halfSurrogate]
        _ = coordinator.currentIssues(in: editor, matchesSource: true)
        revised.suggestions = ["e\u{301}"]
        coordinator.parent.issues = [revised, halfSurrogate]
        let refreshed = coordinator.currentIssues(in: editor, matchesSource: true)
        XCTAssertEqual(Array(refreshed[0].suggestions[0].utf16), Array("e\u{301}".utf16))
        coordinator.didUpdateDecorations(valid)
        XCTAssertFalse(coordinator.needsDecorationUpdate(valid))
        coordinator.parent.selectedIssueID = scalar.id
        XCTAssertTrue(coordinator.needsDecorationUpdate(valid))
        coordinator.didUpdateDecorations(valid)
        coordinator.parent.inspectionRanges = [scalar.nsRange]
        XCTAssertTrue(coordinator.needsDecorationUpdate(valid))
        coordinator.didUpdateDecorations(valid)
        coordinator.invalidateAnnotations()
        XCTAssertTrue(coordinator.needsDecorationUpdate(valid))
        XCTAssertTrue(coordinator.currentIssues(in: editor, matchesSource: false).isEmpty)
        editor.string = "a"
        XCTAssertTrue(coordinator.currentIssues(in: editor, matchesSource: true).isEmpty)
    }

    @MainActor
    func testSelectionDoesNotRecaptureUnchangedFormatting() {
        var publications = 0
        let (editor, coordinator, _) = fixture(selection: NSRange(location: 0, length: 0), capture: { _ in publications += 1 })
        let scroll = NSScrollView()
        editor.delegate = coordinator
        coordinator.attach(editor, in: scroll)
        defer { coordinator.detach() }
        let notification = Notification(name: NSTextView.didChangeSelectionNotification, object: editor)
        coordinator.textViewDidChangeSelection(notification)
        XCTAssertEqual(publications, 1)
        for offset in 0...7 {
            editor.setSelectedRange(NSRange(location: offset, length: 0))
            coordinator.textViewDidChangeSelection(notification)
        }
        XCTAssertEqual(publications, 1)
        editor.textStorage?.addAttribute(.underlineStyle, value: NSUnderlineStyle.single.rawValue, range: NSRange(location: 0, length: 1))
        coordinator.textViewDidChangeSelection(notification)
        XCTAssertEqual(publications, 2)
        coordinator.textViewDidChangeSelection(notification)
        XCTAssertEqual(publications, 2)
    }

    @MainActor
    func testCaretFormattingCombinesCommandsAndTogglesWithoutTyping() {
        let caret = NSRange(location: 3, length: 0)
        let (editor, coordinator, document) = fixture(selection: caret)
        func apply(_ action: RichFormattingAction) {
            coordinator.performFormatting(.init(documentID: document, sourceText: editor.string, selection: caret, action: action), in: editor)
        }
        apply(.bold)
        XCTAssertEqual(RichTextCodec.style(editor.typingAttributes).bold, true)
        apply(.italic)
        var style = RichTextCodec.style(editor.typingAttributes)
        XCTAssertEqual(style.bold, true)
        XCTAssertEqual(style.italic, true)
        apply(.bold)
        style = RichTextCodec.style(editor.typingAttributes)
        XCTAssertNotEqual(style.bold, true)
        XCTAssertEqual(style.italic, true)
        XCTAssertEqual(editor.string, "Bonjour")
        XCTAssertNotEqual(RichTextCodec.style(editor.textStorage!.attributes(at: 3, effectiveRange: nil)).bold, true)
    }

    @MainActor
    func testCaretFormattingPreservesSizeAcrossColorChange() {
        let caret = NSRange(location: 7, length: 0)
        let (editor, coordinator, document) = fixture(selection: caret)
        for action in [RichFormattingAction.size(28), .color("#B42318")] {
            coordinator.performFormatting(.init(documentID: document, sourceText: editor.string, selection: caret, action: action), in: editor)
        }
        let style = RichTextCodec.style(editor.typingAttributes)
        XCTAssertEqual(style.fontSize, 28)
        XCTAssertEqual(style.foregroundColor, "#B42318")
    }

    @MainActor
    func testSelectionFormattingUsesTextAndSupportsNativeUndo() throws {
        let selection = NSRange(location: 0, length: 7)
        let (editor, coordinator, document) = fixture(selection: selection)
        editor.typingAttributes = RichTextCodec.attributes(DocumentTextStyle(bold: true))
        let manager = try XCTUnwrap(editor.undoManager)
        manager.groupsByEvent = false
        manager.beginUndoGrouping()
        coordinator.performFormatting(.init(documentID: document, sourceText: editor.string, selection: selection, action: .bold), in: editor)
        manager.endUndoGrouping()
        XCTAssertEqual(RichTextCodec.style(editor.textStorage!.attributes(at: 0, effectiveRange: nil)).bold, true)
        manager.undo()
        XCTAssertNotEqual(RichTextCodec.style(editor.textStorage!.attributes(at: 0, effectiveRange: nil)).bold, true)
        manager.redo()
        XCTAssertEqual(RichTextCodec.style(editor.textStorage!.attributes(at: 0, effectiveRange: nil)).bold, true)
        XCTAssertEqual(editor.string, "Bonjour")
    }

    @MainActor
    func testCorrectionUndoRestoresStylesOutsideSmallestTextualDiff() throws {
        let (editor, _, _) = fixture(selection: NSRange(location: 0, length: 0))
        let original = "non non"
        let formatting = DocumentFormatting(sourceText: original, spans: [
            .init(start: 0, length: 4, style: .init(bold: true)),
            .init(start: 4, length: 3, style: .init(italic: true))
        ])
        editor.textStorage?.setAttributedString(RichTextCodec.attributed(text: original, formatting: formatting))
        let before = try RichTextCodec.formatting(editor.textStorage!)
        let edit = try RichTextEdit(text: original, formatting: formatting,
                                   range: NSRange(location: 0, length: 4), replacement: "")
        let manager = try XCTUnwrap(editor.undoManager)
        manager.groupsByEvent = false
        manager.beginUndoGrouping()
        XCTAssertTrue(editor.replaceText(with: RichTextCodec.attributed(text: edit.text, formatting: edit.formatting)))
        manager.endUndoGrouping()
        XCTAssertEqual(editor.string, "non")
        XCTAssertEqual(RichTextCodec.style(editor.textStorage!.attributes(at: 0, effectiveRange: nil)).italic, true)
        manager.undo()
        XCTAssertEqual(editor.string, original)
        XCTAssertEqual(try RichTextCodec.formatting(editor.textStorage!), before)
        manager.redo()
        XCTAssertEqual(editor.string, "non")
        XCTAssertEqual(RichTextCodec.style(editor.textStorage!.attributes(at: 0, effectiveRange: nil)).italic, true)
    }

    @MainActor
    func testFinalParagraphRestoresAtCaretAndSavesWhileCaretIsElsewhere() throws {
        let text = "Titre\n"
        let rich = DocumentFormatting(sourceText: text, paragraphs: [
            .init(start: 0, length: 6, alignment: .center, headingLevel: 1),
            .init(start: 6, length: 0, alignment: .right, headingLevel: 3, listKind: .ordered, listLevel: 2)
        ])
        let (editor, _, _) = fixture(selection: NSRange(location: 0, length: 0), text: text, formatting: rich)
        XCTAssertEqual(try editor.captureFormatting().finalEmptyParagraph, rich.finalEmptyParagraph)
        editor.setSelectedRange(NSRange(location: 6, length: 0))
        XCTAssertEqual(editor.typingAttributes[RichTextCodec.headingKey] as? Int, 3)
        XCTAssertEqual((editor.typingAttributes[.paragraphStyle] as? NSParagraphStyle)?.alignment, .right)
        // NSTextView jette les NSTextList quand il recopie les attributs de frappe ;
        // la liste voyage dans les attributs propres à Sillage, seuls relus à
        // l'enregistrement. Le nombre de listes visuelles n'est pas récupérable ici.
        XCTAssertEqual(editor.typingAttributes[RichTextCodec.listKindKey] as? String, "ordered")
        XCTAssertEqual(editor.typingAttributes[RichTextCodec.listLevelKey] as? Int, 2)
        editor.setSelectedRange(NSRange(location: 1, length: 0))
        editor.typingAttributes = RichTextCodec.base()
        let captured = try editor.captureFormatting()
        XCTAssertEqual(captured.finalEmptyParagraph, rich.finalEmptyParagraph)
        XCTAssertEqual(captured.paragraphs.first?.headingLevel, 1)
        XCTAssertEqual(captured.paragraphs.first?.alignment, .center)
        XCTAssertEqual(editor.string, text)
        // Simulate a JSON save and a new native editor, with its caret elsewhere.
        let persisted = try JSONDecoder().decode(DocumentFormatting.self, from: JSONEncoder().encode(captured))
        let (reopened, _, _) = fixture(selection: NSRange(location: 1, length: 0), text: text, formatting: persisted)
        reopened.setSelectedRange(NSRange(location: 6, length: 0))
        XCTAssertEqual(try reopened.captureFormatting().finalEmptyParagraph, rich.finalEmptyParagraph)
        XCTAssertEqual(reopened.typingAttributes[RichTextCodec.listLevelKey] as? Int, 2)
    }

    @MainActor
    func testEmptyParagraphCommandsPublishAndUndoWithoutTyping() throws {
        for text in ["", "Avant\n"] {
            let end = text.utf16.count
            let initial = DocumentParagraph(start: end, length: 0, alignment: .left)
            let rich = DocumentFormatting(sourceText: text, paragraphs: [initial])
            let caret = NSRange(location: end, length: 0)
            var published: DocumentFormatting?
            let (editor, coordinator, document) = fixture(selection: caret, text: text, formatting: rich, capture: { published = $0 })
            let manager = try XCTUnwrap(editor.undoManager)
            manager.groupsByEvent = false
            for action in [RichFormattingAction.alignment(.right), .heading(2), .list(.ordered)] {
                manager.beginUndoGrouping()
                coordinator.performFormatting(.init(documentID: document, sourceText: text, selection: caret, action: action), in: editor)
                manager.endUndoGrouping()
            }
            let formatted = try editor.captureFormatting()
            XCTAssertEqual(published?.finalEmptyParagraph, formatted.finalEmptyParagraph)
            XCTAssertEqual(formatted.finalEmptyParagraph, .init(start: end, length: 0, alignment: .right,
                                                              headingLevel: 2, listKind: .ordered, listLevel: 0))
            manager.undo()
            XCTAssertNil(try editor.captureFormatting().finalEmptyParagraph?.listKind)
            manager.undo()
            XCTAssertNil(try editor.captureFormatting().finalEmptyParagraph?.headingLevel)
            manager.undo()
            XCTAssertEqual(try editor.captureFormatting().finalEmptyParagraph, initial)
            manager.redo(); manager.redo(); manager.redo()
            XCTAssertEqual(try editor.captureFormatting(), formatted)
            XCTAssertEqual(editor.string, text)
        }
    }

    @MainActor
    func testCorrectionAndNativeTextUndoKeepTheDistinctFinalParagraph() throws {
        let original = "non non\n"
        let final = DocumentParagraph(start: 8, length: 0, alignment: .right, headingLevel: 3, listKind: .bullet, listLevel: 2)
        let rich = DocumentFormatting(sourceText: original, paragraphs: [
            .init(start: 0, length: 8, alignment: .center, headingLevel: 1), final
        ])
        let (editor, _, _) = fixture(selection: NSRange(location: 0, length: 0), text: original, formatting: rich)
        let manager = try XCTUnwrap(editor.undoManager)
        manager.groupsByEvent = false
        let before = try editor.captureFormatting()
        let edit = try RichTextEdit(text: original, formatting: rich, range: NSRange(location: 0, length: 4), replacement: "")
        manager.beginUndoGrouping()
        XCTAssertTrue(editor.replaceText(with: RichTextCodec.attributed(text: edit.text, formatting: edit.formatting), formatting: edit.formatting))
        manager.endUndoGrouping()
        let corrected = try editor.captureFormatting()
        XCTAssertEqual(corrected.finalEmptyParagraph, edit.formatting?.finalEmptyParagraph)
        manager.undo()
        XCTAssertEqual(try editor.captureFormatting(), before)
        manager.redo()
        XCTAssertEqual(try editor.captureFormatting(), corrected)
        // A normal edit elsewhere must shift, rather than replace, the final style.
        editor.setSelectedRange(NSRange(location: 0, length: 0))
        manager.beginUndoGrouping()
        editor.insertText("😀", replacementRange: NSRange(location: 0, length: 0))
        manager.endUndoGrouping()
        XCTAssertEqual(try editor.captureFormatting().finalEmptyParagraph?.start, 6)
        XCTAssertEqual(try editor.captureFormatting().finalEmptyParagraph?.listLevel, 2)
        manager.undo()
        XCTAssertEqual(try editor.captureFormatting().finalEmptyParagraph, corrected.finalEmptyParagraph)
        manager.redo()
        XCTAssertEqual(try editor.captureFormatting().finalEmptyParagraph?.start, 6)
        XCTAssertEqual(try editor.captureFormatting().finalEmptyParagraph?.headingLevel, 3)
    }

    @MainActor
    func testTypingIntoEmptyFinalParagraphAndRepeatedUndoRestoresExplicitStyles() throws {
        for original in ["", "Avant\n", "Avant\r\n"] {
            let end = original.utf16.count
            let rich = DocumentFormatting(sourceText: original, paragraphs: [
                .init(start: end, length: 0, alignment: .right, headingLevel: 3, listKind: .ordered, listLevel: 2)
            ])
            let (editor, _, _) = fixture(selection: NSRange(location: end, length: 0), text: original, formatting: rich)
            let manager = try XCTUnwrap(editor.undoManager)
            manager.groupsByEvent = false
            manager.beginUndoGrouping()
            editor.insertText("Suite", replacementRange: NSRange(location: end, length: 0))
            manager.endUndoGrouping()
            let typed = try editor.captureFormatting()
            XCTAssertNil(typed.finalEmptyParagraph)
            XCTAssertEqual(typed.paragraphs.last?.headingLevel, 3)
            XCTAssertEqual(typed.paragraphs.last?.listLevel, 2)
            for _ in 0..<2 {
                manager.undo()
                XCTAssertEqual(editor.string, original)
                XCTAssertEqual(try editor.captureFormatting().finalEmptyParagraph, rich.finalEmptyParagraph)
                manager.redo()
                XCTAssertEqual(try editor.captureFormatting(), typed)
            }
            manager.undo()
            let replacement = "Autre\n"
            let other = DocumentFormatting(sourceText: replacement, paragraphs: [.init(start: 6, length: 0, alignment: .center, listKind: .bullet, listLevel: 0)])
            manager.beginUndoGrouping()
            XCTAssertTrue(editor.replaceText(with: RichTextCodec.attributed(text: replacement, formatting: other), formatting: other))
            manager.endUndoGrouping()
            for _ in 0..<2 {
                manager.undo()
                XCTAssertEqual(try editor.captureFormatting().finalEmptyParagraph, rich.finalEmptyParagraph)
                manager.redo()
                XCTAssertEqual(try editor.captureFormatting().finalEmptyParagraph, other.finalEmptyParagraph)
            }
        }
    }
}
#endif
