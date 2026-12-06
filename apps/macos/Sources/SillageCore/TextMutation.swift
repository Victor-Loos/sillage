import Foundation

public enum TextMutationError: Error, Sendable, Equatable, LocalizedError {
    case invalidRange(TextRange)
    case invalidUTF16Boundary(TextRange)
    case overlappingRanges(TextRange, TextRange)
    case missingSuggestion(issueID: String)

    public var errorDescription: String? {
        switch self {
        case .invalidRange: return "La correction dépasse les limites du texte."
        case .invalidUTF16Boundary: return "La correction coupe une paire de caractères UTF-16."
        case .overlappingRanges: return "Les corrections sélectionnées se chevauchent."
        case .missingSuggestion: return "Une correction ne contient aucune suggestion."
        }
    }
}

/// Ranges always refer to the original text. Reanalyze after editing the document;
/// positions alone cannot detect a stale analysis of text with the same length.
public enum TextMutation {
    public static func applying(issue: WritingIssue, replacement: String, to text: String) throws -> String {
        try applyAll([TextReplacement(range: issue.range, replacement: replacement)], to: text)
    }

    /// Applies every first suggestion, or throws without changing the text.
    public static func applyAll(issues: [WritingIssue], to text: String) throws -> String {
        let replacements = try issues.map { issue in
            guard let suggestion = issue.suggestions.first else {
                throw TextMutationError.missingSuggestion(issueID: issue.id)
            }
            return TextReplacement(range: issue.range, replacement: suggestion)
        }
        return try applyAll(replacements, to: text)
    }

    /// Allows selecting a replacement independently for each issue.
    public static func applyAll(_ replacements: [TextReplacement], to text: String) throws -> String {
        let original = Array(text.utf16)
        return applying(try ordered(replacements, in: original), to: original)
    }

    static func ordered(_ replacements: [TextReplacement], in original: [UInt16]) throws -> [TextReplacement] {
        let ordered = replacements.sorted {
            if $0.range.start == $1.range.start { return $0.range.length < $1.range.length }
            return $0.range.start < $1.range.start
        }

        for replacement in ordered {
            try validate(replacement.range, in: original)
        }
        for (first, second) in zip(ordered, ordered.dropFirst()) {
            let a = first.range
            let b = second.range
            // Two insertions at the same position have ambiguous ordering.
            // An insertion at a replacement's start is ambiguous too.
            guard a.start != b.start, a.start + a.length <= b.start else {
                throw TextMutationError.overlappingRanges(a, b)
            }
        }
        return ordered
    }

    static func applying(_ ordered: [TextReplacement], to original: [UInt16]) -> String {
        var result: [UInt16] = []
        result.reserveCapacity(original.count)
        var cursor = 0
        for replacement in ordered {
            result.append(contentsOf: original[cursor..<replacement.range.start])
            result.append(contentsOf: replacement.replacement.utf16)
            cursor = replacement.range.start + replacement.range.length
        }
        result.append(contentsOf: original[cursor...])
        return String(decoding: result, as: UTF16.self)
    }

    private static func validate(_ range: TextRange, in units: [UInt16]) throws {
        // Subtraction avoids overflowing start + length for untrusted offsets.
        guard range.start >= 0, range.length >= 0, range.start <= units.count,
              range.length <= units.count - range.start else {
            throw TextMutationError.invalidRange(range)
        }
        for offset in [range.start, range.start + range.length] where offset > 0 && offset < units.count {
            let previous = units[offset - 1]
            let next = units[offset]
            if (0xD800...0xDBFF).contains(previous) && (0xDC00...0xDFFF).contains(next) {
                throw TextMutationError.invalidUTF16Boundary(range)
            }
        }
    }
}

public struct TextReplacement: Codable, Sendable, Hashable {
    public var range: TextRange
    public var replacement: String

    public init(range: TextRange, replacement: String) {
        self.range = range
        self.replacement = replacement
    }

    public init(issue: WritingIssue, replacement: String) {
        self.init(range: issue.range, replacement: replacement)
    }
}
