import Foundation

/// Exact source identity for offsets and freshness. String's == also accepts
/// canonically equivalent Unicode spellings, which have different UTF-16 ranges.
struct EditorTextIdentity: Equatable {
    let text: String

    static func == (lhs: Self, rhs: Self) -> Bool { sameText(lhs.text, rhs.text) }

    static func sameText(_ lhs: String, _ rhs: String) -> Bool {
        // Native Swift strings already have UTF-8 storage. Compare those bytes
        // directly without allocating an entire UTF-16 array or decoding each
        // unit. The fallback also covers noncontiguous Cocoa-backed strings.
        if let result = lhs.utf8.withContiguousStorageIfAvailable({ left in
            rhs.utf8.withContiguousStorageIfAvailable { right in
                guard left.count == right.count else { return false }
                return left.isEmpty || left.baseAddress == right.baseAddress
                    || memcmp(left.baseAddress!, right.baseAddress!, left.count) == 0
            }
        }), let result { return result }
        return lhs.utf16.elementsEqual(rhs.utf16)
    }
}

/// The text-only part of an AppKit edit. Character/run styles stay in native
/// storage; only the extra attributes of a zero-length final paragraph need an
/// explicit inverse. A newly created final paragraph still uses the full codec
/// to derive its paragraph style.
struct FinalParagraphTextEdit {
    let text: String
    let hasEmptyFinalParagraph: Bool
    let canReuseFinalAttributes: Bool
    let replacesWholeDocument: Bool

    init?(text: String, range: NSRange, replacement: String, hasFinalAttributes: Bool) {
        let units = text.utf16, count = units.count
        guard range.location >= 0, range.length >= 0, range.location <= count,
              range.length <= count - range.location else { return nil }
        let start = units.index(units.startIndex, offsetBy: range.location)
        let end = units.index(start, offsetBy: range.length)
        var scalars = text.unicodeScalars
        guard let lower = start.samePosition(in: scalars), let upper = end.samePosition(in: scalars) else { return nil }
        // Edit scalars explicitly: combining marks may be valid scalar-safe
        // boundaries even inside a Character. Keep the native storage instead
        // of bridging/copying the entire document through NSString.
        scalars.replaceSubrange(lower..<upper, with: replacement.unicodeScalars)
        self.text = String(scalars)
        hasEmptyFinalParagraph = self.text.isEmpty || self.text.utf16.last == 10
        canReuseFinalAttributes = !hasEmptyFinalParagraph || hasFinalAttributes
        replacesWholeDocument = range.location == 0 && range.length == count
    }
}
