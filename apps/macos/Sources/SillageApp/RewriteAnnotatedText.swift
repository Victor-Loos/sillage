#if os(macOS)
import AppKit
import SwiftUI

/// A separate, read-only NSTextView: annotations never enter the document,
/// the correction editor's undo stack, or the copied text.
@MainActor
struct RewriteAnnotatedText: NSViewRepresentable {
    let text: String
    var changes: [RewriteChange] = []
    var selectedChangeID: Int?
    var accessibilityTitle = "Texte original"
    var highlightColor: Color = SillageTheme.accent
    var chooseChange: (Int) -> Void = { _ in }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = true
        scroll.backgroundColor = .textBackgroundColor
        let editor = RewriteReadOnlyTextView(frame: scroll.contentView.bounds)
        editor.isEditable = false
        editor.isSelectable = true
        editor.isRichText = false
        editor.allowsUndo = false
        editor.usesFindBar = true
        editor.isContinuousSpellCheckingEnabled = false
        editor.isGrammarCheckingEnabled = false
        editor.isAutomaticSpellingCorrectionEnabled = false
        editor.isVerticallyResizable = true
        editor.isHorizontallyResizable = false
        editor.minSize = .zero
        editor.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        editor.autoresizingMask = [.width]
        editor.textContainer?.widthTracksTextView = true
        editor.textContainer?.containerSize = NSSize(width: scroll.contentSize.width, height: CGFloat.greatestFiniteMagnitude)
        editor.textContainerInset = NSSize(width: 30, height: 26)
        editor.backgroundColor = .textBackgroundColor
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 8
        paragraph.paragraphSpacing = 14
        editor.defaultParagraphStyle = paragraph
        editor.font = .systemFont(ofSize: 18)
        editor.textColor = .labelColor
        editor.selectedTextAttributes = [.backgroundColor: NSColor(highlightColor).withAlphaComponent(0.22)]
        scroll.documentView = editor
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let editor = scroll.documentView as? RewriteReadOnlyTextView else { return }
        let textChanged = !RewriteSnapshot.sameText(editor.string, text)
        if textChanged {
            editor.string = text
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineSpacing = 8; paragraph.paragraphSpacing = 14
            editor.textStorage?.setAttributes([
                .font: NSFont.systemFont(ofSize: 18), .foregroundColor: NSColor.labelColor,
                .paragraphStyle: paragraph
            ], range: NSRange(location: 0, length: (text as NSString).length))
        }
        editor.setAccessibilityLabel(accessibilityTitle)
        editor.setAccessibilityHelp(changes.isEmpty ? "Texte en lecture seule. Vous pouvez le sélectionner et le copier."
            : "Passages surlignés. Chaque changement est aussi accessible dans la liste avant et après, à droite.")
        editor.highlightColor = NSColor(highlightColor)
        editor.selectedTextAttributes = [.backgroundColor: NSColor(highlightColor).withAlphaComponent(0.22)]
        editor.changes = changes
        editor.selectedChangeID = selectedChangeID
        editor.chooseChange = chooseChange
        let length = (text as NSString).length
        let color = NSColor(highlightColor)
        let decorationsChanged = textChanged || context.coordinator.changes != changes
            || context.coordinator.selectedID != selectedChangeID || context.coordinator.color != color
        if decorationsChanged, let layout = editor.layoutManager {
            layout.setTemporaryAttributes([:], forCharacterRange: NSRange(location: 0, length: length))
            for change in changes where change.originalRange.length > 0 && NSMaxRange(change.originalRange) <= length {
                let selected = change.id == selectedChangeID
                layout.addTemporaryAttribute(.backgroundColor,
                    value: NSColor(highlightColor).withAlphaComponent(selected ? 0.23 : 0.10),
                    forCharacterRange: change.originalRange)
                if selected {
                    layout.addTemporaryAttribute(.underlineStyle, value: NSUnderlineStyle.single.rawValue, forCharacterRange: change.originalRange)
                    layout.addTemporaryAttribute(.underlineColor, value: NSColor(highlightColor), forCharacterRange: change.originalRange)
                }
            }
        }
        if let id = selectedChangeID, context.coordinator.selectedID != id,
           let change = changes.first(where: { $0.id == id }) {
            editor.scrollRangeToVisible(change.originalRange)
        } else if textChanged { editor.scrollRangeToVisible(NSRange(location: 0, length: 0)) }
        context.coordinator.selectedID = selectedChangeID
        context.coordinator.changes = changes
        context.coordinator.color = color
        if decorationsChanged { editor.needsDisplay = true }
    }

    final class Coordinator {
        var selectedID: Int?
        var changes: [RewriteChange] = []
        var color: NSColor?
    }
}

@MainActor
private final class RewriteReadOnlyTextView: NSTextView {
    var changes: [RewriteChange] = []
    var selectedChangeID: Int?
    var highlightColor = NSColor(SillageTheme.accent)
    var chooseChange: (Int) -> Void = { _ in }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if let insertion = changes.first(where: { $0.originalRange.length == 0 && insertionRect($0.originalRange)?.insetBy(dx: -5, dy: 0).contains(point) == true }) {
            chooseChange(insertion.id)
            return
        }
        let index = characterIndexForInsertion(at: point)
        super.mouseDown(with: event)
        // A drag continues to behave like native text selection and copying.
        if selectedRange().length == 0,
           let change = changes.first(where: { NSLocationInRange(index, $0.originalRange) }) {
            chooseChange(change.id)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        for change in changes where change.originalRange.length == 0 {
            guard let rect = insertionRect(change.originalRange), rect.intersects(dirtyRect) else { continue }
            highlightColor.withAlphaComponent(change.id == selectedChangeID ? 0.9 : 0.5).setFill()
            NSBezierPath(roundedRect: rect, xRadius: 1.5, yRadius: 1.5).fill()
        }
    }

    private func insertionRect(_ range: NSRange) -> NSRect? {
        guard let window, range.location <= (string as NSString).length else { return nil }
        let screen = firstRect(forCharacterRange: range, actualRange: nil)
        guard screen.height > 0 else { return nil }
        let rect = convert(window.convertFromScreen(screen), from: nil)
        return NSRect(x: rect.minX - 2, y: rect.minY + 2, width: 3, height: max(8, rect.height - 4))
    }
}
#endif
