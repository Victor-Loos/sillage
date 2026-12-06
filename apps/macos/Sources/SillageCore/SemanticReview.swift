import Foundation

/// An unchanged source snapshot shared by syntax and meaning inspection.
/// Equality of Swift strings alone would hide NFC/NFD changes to UTF-16 ranges.
public struct InspectionSource: Sendable {
    public let documentID: UUID
    public let fullText: String
    public let text: String
    public let baseOffset: Int
    public var range: TextRange { TextRange(start: baseOffset, length: text.utf16.count) }

    public init?(documentID: UUID, text: String, selection: TextRange? = nil) {
        let units = Array(text.utf16)
        let range = selection ?? TextRange(start: 0, length: units.count)
        guard validInspectionRange(range, in: units) else { return nil }
        let excerpt = String(decoding: units[range.start..<range.start + range.length], as: UTF16.self)
        guard !excerpt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        self.documentID = documentID; self.fullText = text
        self.text = excerpt; self.baseOffset = range.start
    }

    public func isCurrent(documentID: UUID, text: String) -> Bool {
        self.documentID == documentID && fullText.utf16.elementsEqual(text.utf16)
    }

    public func sourceRange(for relativeRange: TextRange) -> TextRange? {
        guard validInspectionRange(relativeRange, in: Array(text.utf16)) else { return nil }
        return TextRange(start: baseOffset + relativeRange.start, length: relativeRange.length)
    }
}

private func validInspectionRange(_ range: TextRange, in units: [UInt16]) -> Bool {
    guard range.start >= 0, range.length > 0, range.start < units.count,
          range.length <= units.count - range.start else { return false }
    let end = range.start + range.length
    return !(0xDC00...0xDFFF).contains(units[range.start]) &&
        (end == units.count || !(0xDC00...0xDFFF).contains(units[end]))
}

public enum SemanticObservationKind: String, Codable, Sendable, Hashable, CaseIterable {
    case ambiguity, logic, tone, reference, certainty, consistency

    public var label: String {
        switch self {
        case .ambiguity: return "Ambiguïté"
        case .logic: return "Enchaînement logique"
        case .tone: return "Ton"
        case .reference: return "Référence"
        case .certainty: return "Degré de certitude"
        case .consistency: return "Cohérence"
        }
    }
}

public struct SemanticEvidence: Codable, Sendable, Hashable {
    public var quote: String
    public var start: Int
    public var length: Int

    public init(quote: String, start: Int, length: Int) {
        self.quote = quote; self.start = start; self.length = length
    }

    public var range: TextRange { TextRange(start: start, length: length) }
}

public struct SemanticObservation: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var kind: SemanticObservationKind
    public var level: String
    public var quote: String
    public var start: Int
    public var length: Int
    public var related: [SemanticEvidence]
    public var explanation: String
    public var question: String

    public init(id: String, kind: SemanticObservationKind, level: String = "candidate",
                quote: String, start: Int, length: Int, related: [SemanticEvidence] = [],
                explanation: String, question: String) {
        self.id = id; self.kind = kind; self.level = level; self.quote = quote
        self.start = start; self.length = length; self.related = related
        self.explanation = explanation; self.question = question
    }

    public var evidence: SemanticEvidence { SemanticEvidence(quote: quote, start: start, length: length) }
}

public enum SemanticReviewError: Error, LocalizedError {
    case invalidEvidence
    public var errorDescription: String? { "Le rapport contient une citation ou une plage qui ne correspond pas au texte soumis." }
}

public struct SemanticReviewResult: Codable, Sendable, Hashable {
    public var observations: [SemanticObservation]
    public var model: String
    public var local: Bool
    public var limitations: [String]

    public init(observations: [SemanticObservation], model: String, local: Bool, limitations: [String]) {
        self.observations = observations; self.model = model; self.local = local; self.limitations = limitations
    }

    /// Evidence must describe exactly the original UTF-16 units, including NFD.
    public func validateEvidence(in text: String) throws {
        let units = Array(text.utf16)
        let normalized = text.precomposedStringWithCanonicalMapping as NSString
        guard observations.count <= 12 else { throw SemanticReviewError.invalidEvidence }
        var ids = Set<String>()
        func nonempty(_ value: String, maximum: Int) -> Bool {
            !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && value.unicodeScalars.count <= maximum
        }
        func isMark(_ scalar: Unicode.Scalar?) -> Bool {
            guard let scalar else { return false }
            switch scalar.properties.generalCategory {
            case .nonspacingMark, .spacingMark, .enclosingMark: return true
            default: return false
            }
        }
        for observation in observations {
            guard observation.level == "candidate", observation.related.count <= 3,
                  !observation.id.isEmpty, ids.insert(observation.id).inserted,
                  nonempty(observation.explanation, maximum: 1200),
                  nonempty(observation.question, maximum: 400) else {
                throw SemanticReviewError.invalidEvidence
            }
            var ranges = Set<TextRange>()
            for proof in [observation.evidence] + observation.related {
                guard validInspectionRange(proof.range, in: units), nonempty(proof.quote, maximum: 1500),
                      ranges.insert(proof.range).inserted else { throw SemanticReviewError.invalidEvidence }
                let end = proof.start + proof.length
                guard units[proof.start..<end].elementsEqual(proof.quote.utf16),
                      proof.start == 0 || !isMark(proof.quote.unicodeScalars.first),
                      end == units.count || !isMark(String(decoding: units[end...], as: UTF16.self).unicodeScalars.first) else {
                    throw SemanticReviewError.invalidEvidence
                }
                let needle = proof.quote.precomposedStringWithCanonicalMapping
                let first = normalized.range(of: needle, options: .literal)
                guard first.location != NSNotFound else { throw SemanticReviewError.invalidEvidence }
                // Search from one UTF-16 unit after the first hit to include
                // overlapping occurrences ("aa" in "aaa" is ambiguous).
                let rest = NSRange(location: first.location + 1, length: normalized.length - first.location - 1)
                guard normalized.range(of: needle, options: .literal, range: rest).location == NSNotFound else {
                    throw SemanticReviewError.invalidEvidence
                }
            }
        }
    }
}
