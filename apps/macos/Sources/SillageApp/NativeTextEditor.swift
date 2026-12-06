#if os(macOS)
import AppKit
import SwiftUI
import SillageCore

@MainActor
struct NativeTextEditor: NSViewRepresentable {
    @Binding var text: String
    var formatting: DocumentFormatting?
    @Binding var formattingRequest: RichFormattingRequest?
    var updateFormatting: (UUID, String, DocumentFormatting) -> Void
    @Binding var selection: NSRange
    @Binding var selectionRequest: NSRange?
    var documentID: UUID
    var isCurrentDocument: (UUID) -> Bool
    var isActive: Bool
    var issues: [WritingIssue]
    var selectedIssueID: String?
    var fontSize: Double
    var inspectionRanges: [NSRange]
    var lookup: () -> Void
    var selectIssue: (WritingIssue) -> Void
    var applySuggestion: (WritingIssue, String) -> Void
    var ignoreIssue: (WritingIssue) -> Void
    var showGuide: (WritingIssue) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true; scroll.autohidesScrollers = true; scroll.drawsBackground = true
        scroll.backgroundColor = .textBackgroundColor
        // The document owns its undo stack, independently of other text fields.
        let editor = DocumentTextView(frame: scroll.contentView.bounds)
        editor.textStorage?.setAttributedString(RichTextCodec.attributed(text: text, formatting: formatting, size: fontSize))
        editor.typingAttributes = RichTextCodec.base(size: fontSize)
        editor.restoreFinalParagraph(formatting: formatting, size: fontSize)
        context.coordinator.lastFormatting = formatting
        editor.delegate = context.coordinator
        editor.isRichText = true; editor.importsGraphics = false; editor.allowsUndo = true
        editor.isAutomaticSpellingCorrectionEnabled = false; editor.isContinuousSpellCheckingEnabled = false; editor.isGrammarCheckingEnabled = false
        editor.isAutomaticQuoteSubstitutionEnabled = false; editor.isAutomaticDashSubstitutionEnabled = false; editor.isAutomaticTextReplacementEnabled = false
        editor.isVerticallyResizable = true; editor.isHorizontallyResizable = false
        editor.minSize = .zero; editor.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        editor.autoresizingMask = [.width]
        editor.textContainer?.widthTracksTextView = true
        editor.textContainer?.containerSize = NSSize(width: scroll.contentSize.width, height: CGFloat.greatestFiniteMagnitude)
        editor.textContainerInset = NSSize(width: 24, height: 22)
        editor.backgroundColor = .textBackgroundColor; editor.insertionPointColor = .labelColor
        editor.selectedTextAttributes = [.backgroundColor: NSColor(SillageTheme.accent).withAlphaComponent(0.24), .foregroundColor: NSColor.labelColor]
        editor.setAccessibilityLabel("Texte à réviser")
        editor.setAccessibilityHelp("Collez ou saisissez un texte. Les détections sont soulignées et détaillées dans le panneau à droite.")
        scroll.documentView = editor
        context.coordinator.attach(editor, in: scroll)
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        let coordinator = context.coordinator
        coordinator.parent = self
        guard let editor = scroll.documentView as? DocumentTextView, let storage = editor.textStorage else { return }
        var matchesSource = Self.sameText(editor.string, text)
        coordinator.prepareUpdate(in: editor, matchesSource: matchesSource)
        if !isActive, editor.window?.firstResponder === editor { editor.window?.makeFirstResponder(nil) }
        guard !editor.hasMarkedText() else { return }
        coordinator.isUpdating = true
        defer { coordinator.isUpdating = false }
        let size = CGFloat(fontSize.isFinite ? min(28, max(14, fontSize)) : 16)
        var changedText = false
        if !matchesSource {
            coordinator.invalidateAnnotations()
            let change = Self.change(from: editor.string, to: text)
            let before = editor.selectedRange()
            let styled = RichTextCodec.attributed(text: text, formatting: formatting, size: Double(size))
            if editor.replaceText(with: styled, formatting: formatting, size: Double(size)) {
                changedText = true
                matchesSource = true
                // Keep an unaffected selection; map positions past the edit by
                // its UTF-16 delta, and collapse a selection intersecting it.
                let end = change.range.location + change.range.length
                let delta = (change.replacement as NSString).length - change.range.length
                let mapped: NSRange
                if before.location >= end {
                    mapped = NSRange(location: before.location + delta, length: before.length)
                } else if before.location + before.length <= change.range.location {
                    mapped = before
                } else {
                    mapped = NSRange(location: change.range.location + (change.replacement as NSString).length, length: 0)
                }
                if valid(mapped, length: storage.length) { editor.setSelectedRange(mapped) }
            }
        }
        if changedText {
            coordinator.lastFormatting = formatting
            coordinator.acceptFormatting(in: editor)
        } else if !Self.sameFormatting(coordinator.lastFormatting, formatting) || (formatting == nil && coordinator.lastFontSize != size) {
            let styled = RichTextCodec.attributed(text: text, formatting: formatting, size: Double(size))
            // Change attributes only; keep AppKit's selection, text and undo history.
            storage.beginEditing()
            styled.enumerateAttributes(in: NSRange(location: 0, length: styled.length)) { attrs, range, _ in
                storage.setAttributes(attrs, range: range)
            }
            storage.endEditing()
            editor.restoreFinalParagraph(formatting: formatting, size: Double(size))
            coordinator.lastFormatting = formatting
            coordinator.acceptFormatting(in: editor)
        }
        coordinator.lastFontSize = size
        if let request = formattingRequest { coordinator.performFormatting(request, in: editor) }
        // Decorations do not belong in text storage or in the user's undo data.
        let currentIssues = coordinator.currentIssues(in: editor, matchesSource: matchesSource)
        if coordinator.needsDecorationUpdate(currentIssues), let layout = editor.layoutManager {
            layout.setTemporaryAttributes([:], forCharacterRange: NSRange(location: 0, length: storage.length))
            for issue in currentIssues {
                let range = NSRange(location: issue.start, length: issue.length)
                guard valid(range, length: storage.length), range.length > 0 else { continue }
                let color = NSColor(SillageTheme.color(for: issue.category))
                layout.addTemporaryAttribute(.underlineStyle, value: NSUnderlineStyle.single.rawValue, forCharacterRange: range)
                layout.addTemporaryAttribute(.underlineColor, value: color, forCharacterRange: range)
                if issue.id == selectedIssueID {
                    layout.addTemporaryAttribute(.backgroundColor, value: NSColor(SillageTheme.accent).withAlphaComponent(0.14), forCharacterRange: range)
                }
            }
            for range in inspectionRanges where valid(range, length: storage.length) {
                layout.addTemporaryAttribute(.backgroundColor, value: NSColor.systemGray.withAlphaComponent(0.14), forCharacterRange: range)
            }
            coordinator.didUpdateDecorations(currentIssues)
        }
        if let requested = selectionRequest {
            if valid(requested, length: storage.length) {
                editor.setSelectedRange(requested); editor.scrollRangeToVisible(requested)
            }
            DispatchQueue.main.async { [weak coordinator] in
                guard let coordinator, coordinator.parent.documentID == documentID, coordinator.parent.isCurrentDocument(documentID),
                      coordinator.parent.selectionRequest == requested else { return }
                coordinator.parent.selectionRequest = nil
            }
        }
        editor.restoreFinalParagraphTypingAttributes()
        coordinator.updateAnnotations(currentIssues, in: editor)
        coordinator.publishSelection(from: editor)
    }

    static func dismantleNSView(_ scroll: NSScrollView, coordinator: Coordinator) {
        coordinator.detach()
    }

    private func valid(_ range: NSRange, length: Int) -> Bool {
        range.location >= 0 && range.length >= 0 && range.location <= length && range.length <= length - range.location
    }

    private static func validIssue(_ issue: WritingIssue, in utf16: [UInt16]) -> Bool {
        guard issue.start >= 0, issue.length >= 0, issue.start <= utf16.count,
              issue.length <= utf16.count - issue.start else { return false }
        // Scalar boundaries, not grapheme boundaries: a combining mark may be
        // a valid detection, but half a surrogate pair must never be selected.
        return [issue.start, issue.start + issue.length].allSatisfy { offset in
            offset == utf16.count || !(0xDC00...0xDFFF).contains(utf16[offset])
        }
    }

    private static func sameText(_ lhs: String, _ rhs: String) -> Bool {
        EditorTextIdentity.sameText(lhs, rhs)
    }

    private static func sameFormatting(_ lhs: DocumentFormatting?, _ rhs: DocumentFormatting?) -> Bool {
        switch (lhs, rhs) {
        case (nil, nil): return true
        case let (lhs?, rhs?):
            return sameText(lhs.sourceText, rhs.sourceText) && lhs.spans == rhs.spans && lhs.paragraphs == rhs.paragraphs
        default: return false
        }
    }

    /// Find the smallest edit without splitting a UTF-16 surrogate pair.
    static func change(from original: String, to updated: String) -> (range: NSRange, replacement: String) {
        let old = Array(original.utf16), new = Array(updated.utf16)
        var prefix = 0
        while prefix < min(old.count, new.count), old[prefix] == new[prefix] { prefix += 1 }
        if prefix > 0, prefix < old.count, (0xDC00...0xDFFF).contains(old[prefix]) { prefix -= 1 }
        var suffix = 0
        while suffix < min(old.count - prefix, new.count - prefix), old[old.count - suffix - 1] == new[new.count - suffix - 1] { suffix += 1 }
        if suffix > 0, (0xDC00...0xDFFF).contains(old[old.count - suffix]) { suffix -= 1 }
        let range = NSRange(location: prefix, length: old.count - prefix - suffix)
        let replacement = (updated as NSString).substring(with: NSRange(location: prefix, length: new.count - prefix - suffix))
        return (range, replacement)
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate, NSPopoverDelegate {
        var parent: NativeTextEditor
        var isUpdating = false
        var lastFontSize: CGFloat?
        var lastFormatting: DocumentFormatting?
        private var handledFormattingRequest: UUID?
        private var formattingGeneration = 0
        private var publishedFormattingRevision: Int?
        private var selectionGeneration = 0
        private weak var editor: DocumentTextView?
        private var documentID: UUID
        private var annotatedText: String?
        private var annotatedIssues: [WritingIssue] = []
        private var validatedIssueInput: [WritingIssue]?
        private var validIssueIndices: [Int]?
        private var decoratedIssues: [WritingIssue]?
        private var decoratedSelectionID: String?
        private var decoratedInspectionRanges: [NSRange] = []
        private var observedIssueID: String?
        private var handledSelectionRequest: NSRange?
        private var presentationGeneration = 0
        private var pendingIssue: WritingIssue?
        private var presentedIssue: WritingIssue?
        private var popover: NSPopover?

        init(_ parent: NativeTextEditor) {
            self.parent = parent
            documentID = parent.documentID
        }

        func attach(_ editor: DocumentTextView, in scroll: NSScrollView) {
            self.editor = editor
            NotificationCenter.default.addObserver(self, selector: #selector(attributesChanged(_:)), name: NSTextStorage.didProcessEditingNotification, object: editor.textStorage)
            editor.issueClick = { [weak self, weak editor] point in
                guard let self, let editor else { return }
                self.selectIssue(at: point, in: editor)
            }
            editor.dismissIssue = { [weak self] in self?.dismissPopover() ?? false }
            editor.finalParagraphChanged = { [weak self, weak editor] in
                guard let self, let editor else { return }
                self.publishFormatting(from: editor)
            }
            editor.windowChanged = { [weak self, weak editor] in
                guard let self, let editor else { return }
                if editor.window == nil || editor.isHiddenOrHasHiddenAncestor {
                    self.dismissPopover()
                } else if let issue = self.pendingIssue {
                    self.schedulePopover(for: issue, in: editor)
                }
            }
            scroll.contentView.postsBoundsChangedNotifications = true
            editor.postsFrameChangedNotifications = true
            NotificationCenter.default.addObserver(self, selector: #selector(viewportChanged(_:)), name: NSView.boundsDidChangeNotification, object: scroll.contentView)
            NotificationCenter.default.addObserver(self, selector: #selector(viewportChanged(_:)), name: NSView.frameDidChangeNotification, object: editor)
        }

        func detach() {
            invalidateAnnotations()
            selectionGeneration += 1
            formattingGeneration += 1
            NotificationCenter.default.removeObserver(self)
            editor?.issueClick = nil
            editor?.dismissIssue = nil
            editor?.windowChanged = nil
            editor?.finalParagraphChanged = nil
            editor?.delegate = nil
            editor = nil
        }

        fileprivate func prepareUpdate(in editor: DocumentTextView, matchesSource: Bool) {
            if documentID != parent.documentID {
                invalidateAnnotations()
                selectionGeneration += 1
                observedIssueID = nil
                handledSelectionRequest = nil
                publishedFormattingRevision = nil
                documentID = parent.documentID
            }
            if !parent.isActive || !parent.isCurrentDocument(documentID) { dismissPopover() }
            if editor.hasMarkedText() || !matchesSource { invalidateAnnotations() }
        }

        func invalidateAnnotations() {
            dismissPopover()
            annotatedText = nil
            annotatedIssues = []
            validatedIssueInput = nil
            validIssueIndices = nil
            // Updates stop while IME composition is active. Clear the old
            // decorations here as well, before those early returns.
            if decoratedIssues != nil, let editor, let layout = editor.layoutManager, let storage = editor.textStorage {
                layout.setTemporaryAttributes([:], forCharacterRange: NSRange(location: 0, length: storage.length))
            }
            decoratedIssues = nil
            decoratedInspectionRanges = []
        }

        func currentIssues(in editor: DocumentTextView, matchesSource: Bool) -> [WritingIssue] {
            guard matchesSource else { return [] }
            if validatedIssueInput == parent.issues {
                // WritingIssue's String equality is canonical; keep the fresh
                // payload even if only a suggestion's Unicode spelling changed.
                annotatedIssues = validIssueIndices.map { indices in indices.map { parent.issues[$0] } } ?? parent.issues
                return annotatedIssues
            }
            // One buffer for a changed analysis, never one per update/issue.
            // Random UTF-16 access to a native UTF-8-backed NSString can scan
            // prefixes repeatedly; the buffer keeps validation linear.
            if parent.issues.isEmpty { annotatedIssues = []; validIssueIndices = nil }
            else {
                let units = Array(editor.string.utf16)
                let indices = parent.issues.indices.filter { NativeTextEditor.validIssue(parent.issues[$0], in: units) }
                validIssueIndices = indices.count == parent.issues.count ? nil : indices
                annotatedIssues = validIssueIndices.map { indices in indices.map { parent.issues[$0] } } ?? parent.issues
            }
            validatedIssueInput = parent.issues
            return annotatedIssues
        }

        func needsDecorationUpdate(_ issues: [WritingIssue]) -> Bool {
            decoratedIssues != issues || decoratedSelectionID != parent.selectedIssueID
                || decoratedInspectionRanges != parent.inspectionRanges
        }

        func didUpdateDecorations(_ issues: [WritingIssue]) {
            decoratedIssues = issues
            decoratedSelectionID = parent.selectedIssueID
            decoratedInspectionRanges = parent.inspectionRanges
        }

        fileprivate func acceptFormatting(in editor: DocumentTextView) {
            publishedFormattingRevision = editor.formattingRevision
        }

        fileprivate func updateAnnotations(_ issues: [WritingIssue], in editor: DocumentTextView) {
            annotatedText = editor.string
            annotatedIssues = issues
            let changedSelection = observedIssueID != parent.selectedIssueID
            let requested = parent.selectionRequest
            let newRequest = requested != nil && requested != handledSelectionRequest
            observedIssueID = parent.selectedIssueID
            handledSelectionRequest = requested

            if let issue = presentedIssue ?? pendingIssue,
               issue.id != parent.selectedIssueID || editor.selectedRange() != issue.nsRange || !isCurrent(issue, in: editor) {
                dismissPopover()
            }
            guard parent.isActive else { return }
            if let issue = issues.first(where: { $0.id == parent.selectedIssueID }),
               (changedSelection || (newRequest && requested == issue.nsRange)),
               isCurrent(issue, in: editor) {
                schedulePopover(for: issue, in: editor)
            } else {
                updatePopoverAnchor(in: editor)
            }
        }

        private func isCurrent(_ issue: WritingIssue, in editor: NSTextView) -> Bool {
            guard parent.isActive, parent.documentID == documentID, parent.isCurrentDocument(documentID),
                  !editor.hasMarkedText(), let annotatedText,
                  NativeTextEditor.sameText(editor.string, parent.text),
                  NativeTextEditor.sameText(annotatedText, editor.string) else { return false }
            return annotatedIssues.contains(issue) && parent.issues.contains(issue)
        }

        private func selectIssue(at point: NSPoint, in editor: DocumentTextView) {
            guard let layout = editor.layoutManager, let container = editor.textContainer,
                  !editor.hasMarkedText() else { return }
            let origin = editor.textContainerOrigin
            let local = NSPoint(x: point.x - origin.x, y: point.y - origin.y)
            layout.ensureLayout(forBoundingRect: NSRect(x: local.x, y: local.y, width: 1, height: 1), in: container)
            let index = layout.characterIndex(for: local, in: container, fractionOfDistanceBetweenInsertionPoints: nil)
            guard index < (editor.string as NSString).length else { return }
            let glyphs = layout.glyphRange(forCharacterRange: NSRange(location: index, length: 1), actualCharacterRange: nil)
            // AppKit returns the nearest character even in blank margins. Only
            // an actual glyph hit should select a detection.
            guard glyphs.length > 0, layout.boundingRect(forGlyphRange: glyphs, in: container).insetBy(dx: -2, dy: -2).contains(local),
                  let issue = annotatedIssues.first(where: { NSLocationInRange(index, $0.nsRange) && isCurrent($0, in: editor) }) else { return }
            parent.selectIssue(issue)
            guard isCurrent(issue, in: editor) else { return }
            // The representable's value is refreshed on SwiftUI's next pass;
            // record this explicit event now, including a repeat click.
            parent.selectedIssueID = issue.id
            observedIssueID = issue.id
            handledSelectionRequest = parent.selectionRequest
            editor.setSelectedRange(issue.nsRange)
            publishSelection(from: editor)
            schedulePopover(for: issue, in: editor)
        }

        private func schedulePopover(for issue: WritingIssue, in editor: DocumentTextView) {
            dismissPopover()
            guard isCurrent(issue, in: editor) else { return }
            editor.setSelectedRange(issue.nsRange)
            pendingIssue = issue
            let generation = presentationGeneration
            DispatchQueue.main.async { [weak self, weak editor] in
                guard let self, let editor, generation == self.presentationGeneration,
                      self.pendingIssue == issue, self.parent.selectedIssueID == issue.id,
                      self.isCurrent(issue, in: editor) else { return }
                // If SwiftUI has not attached the view yet, viewDidMoveToWindow
                // retries this pending request once the anchor is available.
                guard editor.window != nil, !editor.isHiddenOrHasHiddenAncestor else { return }
                self.showPopover(for: issue, in: editor)
            }
        }

        private func showPopover(for issue: WritingIssue, in editor: DocumentTextView) {
            editor.setSelectedRange(issue.nsRange)
            editor.scrollRangeToVisible(issue.nsRange)
            guard let anchor = anchorRect(for: issue, in: editor) else { dismissPopover(); return }
            let content = IssuePopoverContent(issue: issue, apply: { [weak self, weak editor] replacement in
                guard let self, let editor else { return }
                self.performAction(for: issue, in: editor) { self.parent.applySuggestion(issue, replacement) }
            }, ignore: { [weak self, weak editor] in
                guard let self, let editor else { return }
                self.performAction(for: issue, in: editor) { self.parent.ignoreIssue(issue) }
            }, guide: { [weak self, weak editor] in
                guard let self, let editor else { return }
                self.performAction(for: issue, in: editor) { self.parent.showGuide(issue) }
            }, close: { [weak self] in self?.dismissPopover() })
            let host = NSHostingController(rootView: content)
            let popover = NSPopover()
            popover.behavior = .transient
            popover.animates = false
            popover.delegate = self
            popover.contentViewController = host
            popover.contentSize = host.view.fittingSize
            self.popover = popover
            pendingIssue = nil
            presentedIssue = issue
            popover.show(relativeTo: anchor, of: editor, preferredEdge: .maxY)
            publishSelection(from: editor)
        }

        private func performAction(for issue: WritingIssue, in editor: NSTextView, action: () -> Void) {
            let canPerform = presentedIssue == issue && isCurrent(issue, in: editor)
            dismissPopover()
            if canPerform { action() }
        }

        @discardableResult
        private func dismissPopover() -> Bool {
            let wasPresented = popover != nil || pendingIssue != nil
            presentationGeneration += 1
            pendingIssue = nil
            presentedIssue = nil
            let closing = popover
            popover = nil
            closing?.close()
            return wasPresented
        }

        func popoverDidClose(_ notification: Notification) {
            guard let closed = notification.object as? NSPopover, closed === popover else { return }
            dismissPopover()
        }

        private func anchorRect(for issue: WritingIssue, in editor: NSTextView) -> NSRect? {
            guard let layout = editor.layoutManager, let container = editor.textContainer else { return nil }
            layout.ensureLayout(forCharacterRange: issue.nsRange)
            if issue.length == 0 {
                guard let window = editor.window else { return nil }
                let screen = editor.firstRect(forCharacterRange: issue.nsRange, actualRange: nil)
                let rect = editor.convert(window.convertFromScreen(screen), from: nil)
                guard rect.minX.isFinite, rect.minY.isFinite, rect.width.isFinite,
                      rect.height.isFinite, rect.height > 0 else { return nil }
                // NSPopover treats an empty rectangle as the whole view.
                return NSRect(x: rect.minX, y: rect.minY, width: max(1, rect.width), height: rect.height)
            }
            let glyphs = layout.glyphRange(forCharacterRange: issue.nsRange, actualCharacterRange: nil)
            guard glyphs.length > 0 else { return nil }
            var first: NSRect?
            layout.enumerateEnclosingRects(forGlyphRange: glyphs, withinSelectedGlyphRange: NSRange(location: NSNotFound, length: 0), in: container) { rect, stop in
                first = rect
                stop.pointee = true
            }
            guard let first, first.width > 0, first.height > 0 else { return nil }
            let origin = editor.textContainerOrigin
            return first.offsetBy(dx: origin.x, dy: origin.y)
        }

        private func updatePopoverAnchor(in editor: NSTextView) {
            guard let popover, popover.isShown, let issue = presentedIssue else { return }
            guard isCurrent(issue, in: editor), !editor.isHiddenOrHasHiddenAncestor,
                  let anchor = anchorRect(for: issue, in: editor), anchor.intersects(editor.visibleRect) else {
                dismissPopover()
                return
            }
            popover.positioningRect = anchor
        }

        @objc private func viewportChanged(_ notification: Notification) {
            guard !isUpdating, let editor else { return }
            updatePopoverAnchor(in: editor)
        }

        func textView(_ textView: NSTextView, shouldChangeTextIn affectedCharRange: NSRange, replacementString: String?) -> Bool {
            if replacementString != nil { invalidateAnnotations() }
            return true
        }

        func textDidChange(_ notification: Notification) {
            invalidateAnnotations()
            guard !isUpdating, parent.isCurrentDocument(parent.documentID), let editor = notification.object as? NSTextView else { return }
            parent.selection = editor.selectedRange()
            parent.text = editor.string
            publishFormatting(from: editor)
        }
        @objc private func attributesChanged(_ notification: Notification) {
            guard let editor else { return }
            editor.noteFormattingChange()
            guard !isUpdating else { return }
            formattingGeneration += 1
            let generation = formattingGeneration, document = parent.documentID
            DispatchQueue.main.async { [weak self, weak editor] in
                guard let self, let editor, generation == self.formattingGeneration,
                      document == self.parent.documentID else { return }
                self.publishFormatting(from: editor)
            }
        }

        private func publishFormatting(from editor: NSTextView) {
            guard !isUpdating, let editor = editor as? DocumentTextView,
                  publishedFormattingRevision != editor.formattingRevision,
                  !editor.hasMarkedText(), parent.isCurrentDocument(parent.documentID),
                  NativeTextEditor.sameText(parent.text, editor.string),
                  editor.canCaptureFormatting else { return }
            do {
                let value = try editor.captureFormatting()
                lastFormatting = value
                publishedFormattingRevision = editor.formattingRevision
                parent.updateFormatting(parent.documentID, editor.string, value)
            } catch { editor.presentError(error) }
        }

        func performFormatting(_ request: RichFormattingRequest, in editor: DocumentTextView) {
            guard handledFormattingRequest != request.id else { return }
            handledFormattingRequest = request.id
            let document = parent.documentID
            DispatchQueue.main.async { [weak self] in
                guard let self, self.parent.documentID == document,
                      self.parent.formattingRequest?.id == request.id else { return }
                self.parent.formattingRequest = nil
            }
            guard parent.isActive, request.documentID == parent.documentID,
                  parent.isCurrentDocument(request.documentID), !editor.hasMarkedText(),
                  NativeTextEditor.sameText(request.sourceText, editor.string),
                  NativeTextEditor.sameText(parent.text, editor.string),
                  let storage = editor.textStorage, request.selection.location >= 0, request.selection.length >= 0,
                  request.selection.location <= storage.length,
                  request.selection.length <= storage.length - request.selection.location else { return }
            if case .pasteDocument(let value) = request.action {
                let document = parent.documentID
                DispatchQueue.main.async { [weak self, weak editor] in
                    guard let self, let editor, document == self.parent.documentID,
                          self.parent.isCurrentDocument(document), !editor.hasMarkedText(),
                          NativeTextEditor.sameText(request.sourceText, self.parent.text),
                          NativeTextEditor.sameText(request.sourceText, editor.string) else { return }
                    editor.window?.makeFirstResponder(editor)
                    editor.breakUndoCoalescing()
                    editor.insertText(value, replacementRange: NSRange(location: 0, length: (editor.string as NSString).length))
                    editor.undoManager?.setActionName("Coller le texte")
                    editor.breakUndoCoalescing()
                }
                return
            }
            guard editor.selectedRange() == request.selection else { return }
            var range = request.selection
            var attrs = editor.typingAttributes
            // At a caret, previous commands may have changed only the typing
            // attributes. Reading storage would reset them on the next command.
            if range.length > 0 { attrs = storage.attributes(at: range.location, effectiveRange: nil) }
            let paragraphAction: Bool
            switch request.action {
            case .alignment, .heading, .list: paragraphAction = true
            default: paragraphAction = false
            }
            if paragraphAction {
                let lines = DocumentFormatting.lineRanges(in: editor.string)
                let selected = lines.filter { line in
                    if range.length == 0 { return line.location <= range.location && range.location <= line.location + max(0, line.length - 1) }
                    return NSIntersectionRange(line, range).length > 0
                }
                if let first = selected.first, let last = selected.last {
                    range = NSRange(location: first.location, length: last.location + last.length - first.location)
                }
            }
            let before = storage.attributedSubstring(from: range)
            let after = NSMutableAttributedString(attributedString: before)
            let selectedStyle = RichTextCodec.style(attrs)
            func change(_ current: [NSAttributedString.Key: Any]) -> [NSAttributedString.Key: Any] {
                var result = current
                var style = RichTextCodec.style(current)
                switch request.action {
                case .pasteDocument: break
                case .bold: style.bold = selectedStyle.bold != true
                case .italic: style.italic = selectedStyle.italic != true
                case .underline: style.underline = selectedStyle.underline != true
                case .strikethrough: style.strikethrough = selectedStyle.strikethrough != true
                case .family(let family): style.fontFamily = family
                case .size(let size): style.fontSize = size
                case .color(let color): style.foregroundColor = color
                case .alignment(let alignment):
                    let paragraph = ((current[.paragraphStyle] as? NSParagraphStyle)?.mutableCopy() as? NSMutableParagraphStyle) ?? NSMutableParagraphStyle()
                    switch alignment {
                    case .left: paragraph.alignment = .left
                    case .center: paragraph.alignment = .center
                    case .right: paragraph.alignment = .right
                    case .justified: paragraph.alignment = .justified
                    }
                    result[.paragraphStyle] = paragraph
                case .heading(let heading):
                    result[RichTextCodec.headingKey] = heading
                    style.fontSize = heading.map { max(16, 30 - Double($0) * 2) } ?? 16
                    style.bold = heading != nil
                case .list(let kind):
                    let paragraph = ((current[.paragraphStyle] as? NSParagraphStyle)?.mutableCopy() as? NSMutableParagraphStyle) ?? NSMutableParagraphStyle()
                    paragraph.textLists = kind.map { [NSTextList(markerFormat: $0 == .ordered ? .decimal : .disc, options: 0)] } ?? []
                    paragraph.headIndent = kind == nil ? 0 : 24; paragraph.firstLineHeadIndent = 0
                    result[.paragraphStyle] = paragraph
                    result[RichTextCodec.listKindKey] = kind?.rawValue
                    result[RichTextCodec.listLevelKey] = kind == nil ? nil : 0
                }
                let character = RichTextCodec.attributes(style)
                for key in [NSAttributedString.Key.font, .foregroundColor] { result[key] = character[key] }
                result[.underlineStyle] = style.underline == true ? NSUnderlineStyle.single.rawValue : 0
                result[.strikethroughStyle] = style.strikethrough == true ? NSUnderlineStyle.single.rawValue : 0
                return result
            }
            before.enumerateAttributes(in: NSRange(location: 0, length: before.length)) { attrs, run, _ in after.setAttributes(change(attrs), range: run) }
            let typing = change(attrs)
            if range.length > 0 {
                editor.replaceFormatting(in: range, with: after)
            }
            editor.replaceTypingAttributes(with: typing, undoable: range.length == 0)
            editor.window?.makeFirstResponder(editor)
            // A zero-length paragraph has no storage notification. Publish it
            // now, before a save, close or document switch can overtake the edit.
            if !isUpdating { publishFormatting(from: editor) }
            let formattingDocument = parent.documentID
            DispatchQueue.main.async { [weak self, weak editor] in
                guard let self, let editor, formattingDocument == self.parent.documentID else { return }
                self.publishFormatting(from: editor)
            }
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard !isUpdating, parent.isCurrentDocument(parent.documentID), let editor = notification.object as? NSTextView else { return }
            if editor.hasMarkedText() { invalidateAnnotations() }
            if let issue = presentedIssue ?? pendingIssue, editor.selectedRange() != issue.nsRange { dismissPopover() }
            publishSelection(from: editor)
            if !editor.hasMarkedText() { publishFormatting(from: editor) }
        }
        func textViewDidChangeTypingAttributes(_ notification: Notification) {
            guard !isUpdating, parent.isCurrentDocument(parent.documentID),
                  let editor = notification.object as? DocumentTextView else { return }
            if editor.captureFinalParagraphTypingAttributes() { publishFormatting(from: editor) }
        }
        func publishSelection(from editor: NSTextView) {
            selectionGeneration += 1
            let generation = selectionGeneration, documentID = parent.documentID
            DispatchQueue.main.async { [weak self, weak editor] in
                guard let self, let editor, generation == self.selectionGeneration,
                      self.parent.documentID == documentID, self.parent.isCurrentDocument(documentID),
                      NativeTextEditor.sameText(self.parent.text, editor.string) else { return }
                let range = editor.selectedRange()
                if self.parent.selection != range { self.parent.selection = range }
            }
        }
        func textView(_ view: NSTextView, menu: NSMenu, for event: NSEvent, at charIndex: Int) -> NSMenu? {
            parent.selection = view.selectedRange()
            menu.addItem(.separator())
            let item = NSMenuItem(title: "Rechercher dans Sillage", action: #selector(lookupWord(_:)), keyEquivalent: "")
            item.target = self; item.isEnabled = view.selectedRange().length > 0; menu.addItem(item)
            return menu
        }
        @objc func lookupWord(_ sender: NSMenuItem) { if parent.isCurrentDocument(parent.documentID) { parent.lookup() } }
    }
}

@MainActor
private struct IssuePopoverContent: View {
    let issue: WritingIssue
    let apply: (String) -> Void
    let ignore: () -> Void
    let guide: () -> Void
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 12) {
                if let suggestion = issue.suggestions.first {
                    if issue.suggestions.count > 1 {
                        Menu {
                            ForEach(Array(issue.suggestions.enumerated()), id: \.offset) { _, replacement in
                                Button(replacement.isEmpty ? "Supprimer" : replacement) { apply(replacement) }
                            }
                        } label: { suggestionLabel(suggestion) }
                            .menuStyle(.borderlessButton)
                            .help("Choisir une autre suggestion")
                    } else {
                        suggestionLabel(suggestion)
                    }
                    Button("Corriger", systemImage: "checkmark") { apply(suggestion) }
                        .help(suggestion.isEmpty ? "Supprimer le texte sélectionné" : "Remplacer par la suggestion")
                } else {
                    Text("Sans suggestion").font(.system(size: 11)).foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                }
                Button("Ignorer la règle", action: ignore)
                    .help("Désactiver cette règle pour toutes ses détections")
            }
            .font(.system(size: 11))
            .buttonStyle(.borderless)
            Divider()
            Text(issue.message)
                .font(.system(size: 12))
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            if !issue.explanation.isEmpty, issue.explanation != issue.message {
                Text(issue.explanation)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
            HStack {
                if issue.guideID != nil {
                    Button("Comprendre cette règle", action: guide)
                        .buttonStyle(.link).font(.system(size: 11))
                }
                Spacer(minLength: 0)
                Text(issue.source).font(.system(size: 9)).foregroundStyle(.secondary)
            }
        }
        .padding(12)
        .frame(width: 350, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .onExitCommand(perform: close)
    }

    private func suggestionLabel(_ suggestion: String) -> some View {
        Text(suggestion.isEmpty ? "Supprimer" : suggestion)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(SillageTheme.suggestion)
            .lineLimit(1).truncationMode(.tail)
            .frame(maxWidth: .infinity, alignment: .leading)
            .help(suggestion.isEmpty ? "Supprimer" : suggestion)
    }
}

@MainActor
final class DocumentTextView: NSTextView {
    private let documentUndoManager = UndoManager()
    private(set) var formattingRevision = 0
    func noteFormattingChange() { formattingRevision &+= 1 }
    private struct FinalParagraphState {
        let text: String
        let attributes: [NSAttributedString.Key: Any]?
    }
    private var finalParagraphState: FinalParagraphState?
    private var selectionChangeDepth = 0
    private var restoringFinalParagraph = false
    var issueClick: ((NSPoint) -> Void)?
    var dismissIssue: (() -> Bool)?
    var windowChanged: (() -> Void)?
    var finalParagraphChanged: (() -> Void)?
    override var undoManager: UndoManager? { documentUndoManager }

    private var hasEmptyFinalParagraph: Bool { string.isEmpty || string.utf16.last == 10 }
    private var isAtEmptyFinalParagraph: Bool {
        hasEmptyFinalParagraph && selectedRange() == NSRange(location: (string as NSString).length, length: 0)
    }
    var canCaptureFormatting: Bool {
        guard documentUndoManager.isUndoing || documentUndoManager.isRedoing, let state = finalParagraphState else { return true }
        return EditorTextIdentity.sameText(state.text, string)
    }

    func restoreFinalParagraph(formatting: DocumentFormatting?, size: Double = 16) {
        let saved = finalParagraphState.flatMap { EditorTextIdentity.sameText($0.text, string) ? $0.attributes : nil }
        let attrs = hasEmptyFinalParagraph
            ? RichTextCodec.finalParagraphAttributes(text: string, formatting: formatting, size: size, preserving: saved) ?? RichTextCodec.base(size: size)
            : nil
        finalParagraphState = FinalParagraphState(text: string, attributes: attrs)
        restoreFinalParagraphTypingAttributes()
    }

    /// Keep the source identity with the extra attributes, just like the
    /// portable formatting. A caret in another paragraph cannot overwrite them.
    func captureFormatting() throws -> DocumentFormatting {
        guard canCaptureFormatting else { throw DocumentFormattingError.staleSource }
        synchronizeFinalParagraph()
        return try RichTextCodec.formatting((textStorage as NSAttributedString?) ?? NSAttributedString(string: string),
                                           finalParagraphAttributes: finalParagraphState?.attributes)
    }

    @discardableResult
    func captureFinalParagraphTypingAttributes() -> Bool {
        guard selectionChangeDepth == 0, !restoringFinalParagraph, !hasMarkedText(),
              !documentUndoManager.isUndoing, !documentUndoManager.isRedoing, isAtEmptyFinalParagraph,
              let state = finalParagraphState, EditorTextIdentity.sameText(state.text, string) else { return false }
        let attributes = copiedTypingAttributes()
        if let previous = state.attributes, (previous as NSDictionary).isEqual(attributes as NSDictionary) { return false }
        finalParagraphState = FinalParagraphState(text: string, attributes: attributes)
        noteFormattingChange()
        return true
    }

    private func copiedTypingAttributes() -> [NSAttributedString.Key: Any] {
        var attrs = typingAttributes
        if let paragraph = attrs[.paragraphStyle] as? NSParagraphStyle { attrs[.paragraphStyle] = paragraph.copy() }
        return attrs
    }

    func restoreFinalParagraphTypingAttributes() {
        guard !hasMarkedText(), isAtEmptyFinalParagraph, let state = finalParagraphState,
              EditorTextIdentity.sameText(state.text, string), let attrs = state.attributes else { return }
        restoringFinalParagraph = true
        typingAttributes = attrs
        restoringFinalParagraph = false
    }

    private func beginSelectionChange() {
        captureFinalParagraphTypingAttributes()
        selectionChangeDepth += 1
    }

    private func endSelectionChange() {
        selectionChangeDepth -= 1
        if selectionChangeDepth == 0 { restoreFinalParagraphTypingAttributes() }
    }

    override func setSelectedRange(_ charRange: NSRange) {
        beginSelectionChange()
        defer { endSelectionChange() }
        super.setSelectedRange(charRange)
    }

    override func setSelectedRange(_ charRange: NSRange, affinity: NSSelectionAffinity, stillSelecting flag: Bool) {
        beginSelectionChange()
        defer { endSelectionChange() }
        super.setSelectedRange(charRange, affinity: affinity, stillSelecting: flag)
    }

    override func setSelectedRanges(_ ranges: [NSValue], affinity: NSSelectionAffinity, stillSelecting flag: Bool) {
        beginSelectionChange()
        defer { endSelectionChange() }
        super.setSelectedRanges(ranges, affinity: affinity, stillSelecting: flag)
    }

    /// Attribute-only caret commands also need an inverse: there is no text
    /// edit for NSTextView to put on its undo stack.
    func replaceTypingAttributes(with attrs: [NSAttributedString.Key: Any], undoable: Bool) {
        let previous = copiedTypingAttributes()
        if undoable {
            breakUndoCoalescing()
            let source = string
            let selection = selectedRange()
            undoManager?.registerUndo(withTarget: self) { target in
                guard EditorTextIdentity.sameText(target.string, source), !target.hasMarkedText() else { return }
                target.setSelectedRange(selection)
                target.replaceTypingAttributes(with: previous, undoable: true)
            }
            undoManager?.setActionName("Mettre en forme")
        }
        restoringFinalParagraph = true
        typingAttributes = attrs
        restoringFinalParagraph = false
        if isAtEmptyFinalParagraph {
            finalParagraphState = FinalParagraphState(text: string, attributes: copiedTypingAttributes())
            noteFormattingChange()
        }
        if undoable { breakUndoCoalescing() }
        finalParagraphChanged?()
    }

    private func restoreFinalParagraphState(_ state: FinalParagraphState, inverse: FinalParagraphState? = nil) {
        let inverse = inverse ?? finalParagraphState ?? FinalParagraphState(text: string, attributes: nil)
        undoManager?.registerUndo(withTarget: self) { $0.restoreFinalParagraphState(inverse, inverse: state) }
        finalParagraphState = state
        noteFormattingChange()
        restoreFinalParagraphTypingAttributes()
        // During undo this can precede the native text inverse. The source
        // guard in the coordinator defers publishing until didChangeText.
        if EditorTextIdentity.sameText(state.text, string) { finalParagraphChanged?() }
    }

    override func shouldChangeText(in affectedCharRange: NSRange, replacementString: String?) -> Bool {
        // AppKit requires its edit/delegate setup at the start of an override.
        guard super.shouldChangeText(in: affectedCharRange, replacementString: replacementString) else { return false }
        if documentUndoManager.isUndoing || documentUndoManager.isRedoing {
            return true
        }
        synchronizeFinalParagraph()
        captureFinalParagraphTypingAttributes()
        guard let previous = finalParagraphState else { return true }
        guard let replacementString else { return true }
        if let edit = FinalParagraphTextEdit(text: previous.text, range: affectedCharRange,
                                            replacement: replacementString, hasFinalAttributes: previous.attributes != nil),
           edit.canReuseFinalAttributes {
            // An ordinary edit never needs to enumerate character styles or
            // remap every paragraph just to carry the extra final attributes.
            // A whole replacement still supplies its own explicit styles.
            let attrs = edit.hasEmptyFinalParagraph ? previous.attributes : nil
            if previous.attributes != nil && (attrs == nil || edit.replacesWholeDocument) {
                undoManager?.registerUndo(withTarget: self) { $0.restoreFinalParagraphState(previous) }
            }
            finalParagraphState = FinalParagraphState(text: edit.text, attributes: attrs)
            return true
        }
        let formatted = try? captureFormatting()
        guard let updated = try? formatted?.replacingCharacters(in: affectedCharRange, with: replacementString) else { return true }
        var attrs: [NSAttributedString.Key: Any]?
        var preservesFinalAttributes = false
        if let paragraph = updated.finalEmptyParagraph {
            if var original = formatted?.finalEmptyParagraph, let saved = previous.attributes {
                original.start = paragraph.start
                if original == paragraph { attrs = saved; preservesFinalAttributes = true }
            }
            if attrs == nil {
                attrs = RichTextCodec.paragraphAttributes(paragraph, preserving: previous.attributes ?? copiedTypingAttributes())
            }
        } else if updated.sourceText.isEmpty || updated.sourceText.utf16.last == 10 {
            attrs = copiedTypingAttributes()
        }
        // Only retain an undo snapshot when attributes appear, disappear or
        // change, or when a whole replacement can supply new explicit styles.
        // An ordinary edit elsewhere just shifts the saved final paragraph;
        // retaining the entire source for every such keystroke is unnecessary.
        let wholeDocument = affectedCharRange.location == 0 && affectedCharRange.length == previous.text.utf16.count
        if (previous.attributes != nil || attrs != nil) && (!preservesFinalAttributes || wholeDocument) {
            // Register after AppKit's text inverse, in the same group.
            undoManager?.registerUndo(withTarget: self) { $0.restoreFinalParagraphState(previous) }
        }
        finalParagraphState = FinalParagraphState(text: updated.sourceText, attributes: attrs)
        return true
    }

    private func synchronizeFinalParagraph() {
        if let state = finalParagraphState, EditorTextIdentity.sameText(state.text, string) { return }
        // Also covers native undo/redo and input methods that batch mutations.
        var attrs: [NSAttributedString.Key: Any]?
        if hasEmptyFinalParagraph {
            attrs = copiedTypingAttributes()
            if let state = finalParagraphState, let saved = state.attributes,
               let portable = try? RichTextCodec.formatting(NSAttributedString(string: ""), finalParagraphAttributes: saved),
               var paragraph = portable.finalEmptyParagraph {
                paragraph.start = state.text.utf16.count
                let old = DocumentFormatting(sourceText: state.text, paragraphs: [paragraph])
                if let mapped = try? old.updatingText(to: string), mapped.finalEmptyParagraph != nil { attrs = saved }
            }
        }
        finalParagraphState = FinalParagraphState(text: string, attributes: attrs)
    }

    override func didChangeText() {
        noteFormattingChange()
        synchronizeFinalParagraph()
        restoreFinalParagraphTypingAttributes()
        super.didChangeText()
    }

    /// Model edits can move styles outside the smallest textual diff (for
    /// example, deleting the first of two identical words). Record the complete
    /// attributed inverse so native undo restores both text and those styles.
    @discardableResult
    func replaceText(with value: NSAttributedString, formatting: DocumentFormatting? = nil, size: Double = 16) -> Bool {
        guard !hasMarkedText(), let storage = textStorage else { return false }
        breakUndoCoalescing()
        defer { breakUndoCoalescing() }
        guard shouldChangeText(in: NSRange(location: 0, length: storage.length), replacementString: value.string) else { return false }
        storage.setAttributedString(value)
        restoreFinalParagraph(formatting: formatting, size: size)
        didChangeText()
        undoManager?.setActionName("Modifier le texte")
        return true
    }

    /// Attribute edits have their own inverse on this document's native undo stack.
    func replaceFormatting(in range: NSRange, with value: NSAttributedString) {
        guard let storage = textStorage, range.location >= 0, range.length >= 0,
              range.location <= storage.length, range.length <= storage.length - range.location,
              value.length == range.length else { return }
        let previous = storage.attributedSubstring(from: range)
        breakUndoCoalescing()
        undoManager?.registerUndo(withTarget: self) { target in target.replaceFormatting(in: range, with: previous) }
        storage.beginEditing()
        value.enumerateAttributes(in: NSRange(location: 0, length: value.length)) { attrs, run, _ in
            storage.setAttributes(attrs, range: NSRange(location: range.location + run.location, length: run.length))
        }
        storage.endEditing()
        noteFormattingChange()
        undoManager?.setActionName("Mettre en forme")
        breakUndoCoalescing()
    }

    override func paste(_ sender: Any?) {
        // Never route rich paste around the sanitizer during composition.
        // Leave the input method's marked range intact until it commits.
        guard !hasMarkedText() else { return }
        do {
            guard let value = try RichTextCodec.pasted(from: .general) else { return }
            insertText(value, replacementRange: selectedRange())
        } catch { presentError(error) }
    }

    override func readSelection(from pboard: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
        guard [.rtf, .html, .string].contains(type), !hasMarkedText() else { return false }
        do {
            guard let value = try RichTextCodec.pasted(from: pboard) else { return false }
            insertText(value, replacementRange: selectedRange())
            return true
        } catch { presentError(error); return false }
    }

    override func copy(_ sender: Any?) {
        guard let storage = textStorage, selectedRange().length > 0 else { return }
        do { try RichTextCodec.copy(storage.attributedSubstring(from: selectedRange())) }
        catch { presentError(error) }
    }

    override func mouseDown(with event: NSEvent) {
        // Let NSTextView handle the input method, word selection and dragging.
        // Only a plain click ending at a caret opens a correction.
        let wasComposing = hasMarkedText()
        super.mouseDown(with: event)
        guard !wasComposing, !hasMarkedText(), event.clickCount == 1,
              event.modifierFlags.intersection([.shift, .control, .option, .command]).isEmpty,
              selectedRange().length == 0 else { return }
        issueClick?(convert(event.locationInWindow, from: nil))
    }

    override func cancelOperation(_ sender: Any?) {
        if !hasMarkedText(), dismissIssue?() == true { return }
        super.cancelOperation(sender)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        windowChanged?()
    }

    override func viewDidHide() {
        super.viewDidHide()
        _ = dismissIssue?()
    }
}

extension NSFont {
    func withDesign(_ design: NSFontDescriptor.SystemDesign) -> NSFont? {
        guard let descriptor = fontDescriptor.withDesign(design) else { return nil }
        return NSFont(descriptor: descriptor, size: pointSize)
    }
}
#endif
