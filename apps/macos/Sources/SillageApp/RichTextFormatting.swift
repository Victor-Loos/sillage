import Foundation
import SillageCore

/// Retain the actual edit range even when repeated text admits a different,
/// equally small textual diff. That other range can carry different styles.
struct RichTextEdit {
    let text: String
    let formatting: DocumentFormatting?

    init(text: String, formatting: DocumentFormatting?, range: NSRange, replacement: String) throws {
        self.text = try TextMutation.applyAll([
            TextReplacement(range: TextRange(range), replacement: replacement)
        ], to: text)
        self.formatting = try formatting?.validated(for: text).replacingCharacters(in: range, with: replacement)
    }
}

#if os(macOS)
import AppKit

typealias RichTextCodec = RichDocumentCodec
typealias RichHTMLImport = RichHTMLDocumentImport

enum RichFormattingAction {
    case bold, italic, underline, strikethrough
    case family(String), size(Double), color(String)
    case alignment(DocumentAlignment), heading(Int?), list(DocumentListKind?)
    case pasteDocument(NSAttributedString)
}

struct RichFormattingRequest {
    let id = UUID()
    let documentID: UUID
    let sourceText: String
    let selection: NSRange
    let action: RichFormattingAction
}
#endif
