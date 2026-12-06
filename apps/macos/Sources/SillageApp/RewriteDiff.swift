import Foundation

/// A comparison belongs to this exact document and these exact UTF-16 strings.
/// Swift String equality alone treats canonically equivalent spellings as equal.
struct RewriteSnapshot: Hashable, Sendable {
    let documentID: UUID
    let original: String
    let proposal: String

    static func sameText(_ lhs: String, _ rhs: String) -> Bool {
        EditorTextIdentity.sameText(lhs, rhs)
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.documentID == rhs.documentID && sameText(lhs.original, rhs.original)
            && sameText(lhs.proposal, rhs.proposal)
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(documentID)
        hasher.combine(original.utf16.count)
        for unit in original.utf16 { hasher.combine(unit) }
        hasher.combine(proposal.utf16.count)
        for unit in proposal.utf16 { hasher.combine(unit) }
    }
}

struct RewriteChange: Identifiable, Equatable, Sendable {
    let id: Int
    let originalRange: NSRange
    let proposalRange: NSRange
    let before: String
    let after: String

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.id == rhs.id && lhs.originalRange == rhs.originalRange && lhs.proposalRange == rhs.proposalRange
            && RewriteSnapshot.sameText(lhs.before, rhs.before) && RewriteSnapshot.sameText(lhs.after, rhs.after)
    }

    var kind: String {
        if before.isEmpty { return "Ajout" }
        if after.isEmpty { return "Suppression" }
        return "Remplacement"
    }

    /// A short context, cut only at extended grapheme boundaries.
    func context(in text: String, proposed: Bool = false) -> String {
        let nsRange = proposed ? proposalRange : originalRange
        guard let range = Range(nsRange, in: text) else { return "" }
        let start = text.index(range.lowerBound, offsetBy: -65, limitedBy: text.startIndex) ?? text.startIndex
        let end = text.index(range.upperBound, offsetBy: 65, limitedBy: text.endIndex) ?? text.endIndex
        return (start == text.startIndex ? "" : "…") + String(text[start..<end])
            + (end == text.endIndex ? "" : "…")
    }

    static func display(_ text: String, empty: String) -> String {
        if text.isEmpty { return empty }
        if text.allSatisfy(\.isWhitespace) {
            return text.map { character in
                if character == "\n" || character == "\r\n" || character == "\r" { return "↵" }
                if character == "\t" { return "⇥" }
                if character == "\u{00A0}" { return "⍽" }
                return "␣"
            }.joined()
        }
        return text
    }
}

struct RewriteComparison: Sendable {
    static let characterLimit = 12_000
    // Myers' frontier is at most 515 integers; its trace is under 1.1 MiB.
    // The work budget also bounds long matching snakes on repetitive input.
    private static let maximumEditDistance = 256
    private static let workLimit = 1_000_000

    let snapshot: RewriteSnapshot
    let changes: [RewriteChange]
    let exceedsLimit: Bool
    let groupedChanges: Bool

    init(snapshot: RewriteSnapshot) {
        self = Self(snapshot: snapshot, isCancelled: { false })!
    }

    /// A cancelled SwiftUI task must also stop its detached CPU work. No
    /// partial comparison can escape the worker or be published as a result.
    static func compute(snapshot: RewriteSnapshot) async -> Self? {
        guard !Task.isCancelled else { return nil }
        let worker = Task.detached(priority: .userInitiated) {
            Self(snapshot: snapshot, isCancelled: { Task.isCancelled })
        }
        return await withTaskCancellationHandler {
            let result = await worker.value
            return Task.isCancelled ? nil : result
        } onCancel: {
            worker.cancel()
        }
    }

    private init?(snapshot: RewriteSnapshot, isCancelled: () -> Bool) {
        self.snapshot = snapshot
        guard !isCancelled() else { return nil }
        guard snapshot.original.unicodeScalars.prefix(Self.characterLimit + 1).count <= Self.characterLimit,
              snapshot.proposal.unicodeScalars.prefix(Self.characterLimit + 1).count <= Self.characterLimit else {
            changes = []; exceedsLimit = true; groupedChanges = false
            return
        }
        exceedsLimit = false
        if RewriteSnapshot.sameText(snapshot.original, snapshot.proposal) {
            changes = []; groupedChanges = false
            return
        }
        let original = Self.tokens(snapshot.original), proposal = Self.tokens(snapshot.proposal)
        guard !isCancelled() else { return nil }
        var prefix = 0
        while prefix < min(original.count, proposal.count), original[prefix].units == proposal[prefix].units {
            prefix += 1
        }
        var suffix = 0
        while suffix < min(original.count, proposal.count) - prefix,
              original[original.count - suffix - 1].units == proposal[proposal.count - suffix - 1].units {
            suffix += 1
        }
        let a = Array(original[prefix..<(original.count - suffix)])
        let b = Array(proposal[prefix..<(proposal.count - suffix)])
        let spans: [Span]
        if let operations = Self.editScript(a, b, isCancelled: isCancelled) {
            groupedChanges = false
            spans = Self.spans(operations, offset: prefix, original: original, proposal: proposal)
        } else {
            // A truthful replacement of the entire differing middle, never a
            // partial/truncated proposal. Common prefix and suffix remain intact.
            groupedChanges = true
            spans = [Span(original: prefix..<(original.count - suffix), proposal: prefix..<(proposal.count - suffix))]
        }
        guard !isCancelled() else { return nil }
        let source = snapshot.original as NSString, result = snapshot.proposal as NSString
        changes = spans.enumerated().map { index, span in
            let oldRange = Self.range(span.original, tokens: original, length: source.length)
            let newRange = Self.range(span.proposal, tokens: proposal, length: result.length)
            return RewriteChange(id: index, originalRange: oldRange, proposalRange: newRange,
                                 before: source.substring(with: oldRange), after: result.substring(with: newRange))
        }
    }

    private struct Token {
        var units: [UInt16]
        let start: Int
        var whitespace: Bool
    }

    private static func tokens(_ text: String) -> [Token] {
        let units = Array(text.utf16)
        var result: [Token] = [], offset = 0, start = 0, previousKind = -1
        for character in text {
            let kind: Int
            if character.isWhitespace { kind = 0 }
            else if character.unicodeScalars.allSatisfy({
                CharacterSet.alphanumerics.contains($0) || CharacterSet.nonBaseCharacters.contains($0)
            }) { kind = 1 }
            else { kind = 2 }
            // Words and whitespace are readable units. Punctuation and emoji
            // remain individual, complete graphemes (including ZWJ sequences).
            if offset > start, kind == 2 || kind != previousKind {
                result.append(Token(units: Array(units[start..<offset]), start: start, whitespace: previousKind == 0))
                start = offset
            }
            offset += character.unicodeScalars.reduce(0) { $0 + ($1.value > 0xFFFF ? 2 : 1) }
            previousKind = kind
        }
        if offset > start {
            result.append(Token(units: Array(units[start..<offset]), start: start, whitespace: previousKind == 0))
        }
        return result
    }

    private enum Edit { case equal, remove, insert }
    private struct Span { var original: Range<Int>; var proposal: Range<Int> }

    private static func editScript(_ a: [Token], _ b: [Token], isCancelled: () -> Bool) -> [Edit]? {
        if a.isEmpty { return Array(repeating: .insert, count: b.count) }
        if b.isEmpty { return Array(repeating: .remove, count: a.count) }
        let limit = min(maximumEditDistance, a.count + b.count), offset = limit + 1
        var frontier = Array(repeating: 0, count: 2 * limit + 3)
        var trace: [[Int]] = [], work = 0
        for distance in 0...limit {
            guard !isCancelled() else { return nil }
            trace.append(frontier)
            for diagonal in stride(from: -distance, through: distance, by: 2) {
                work += 1
                if work > workLimit { return nil }
                let k = offset + diagonal
                var x = diagonal == -distance || (diagonal != distance && frontier[k - 1] < frontier[k + 1])
                    ? frontier[k + 1] : frontier[k - 1] + 1
                var y = x - diagonal
                while x < a.count, y < b.count, a[x].units == b[y].units {
                    x += 1; y += 1; work += 1
                    if work > workLimit { return nil }
                }
                frontier[k] = x
                if x >= a.count, y >= b.count {
                    var edits: [Edit] = [], old = a.count, new = b.count
                    for step in stride(from: distance, through: 1, by: -1) {
                        let previous = trace[step], diagonal = old - new, k = offset + diagonal
                        let previousDiagonal = diagonal == -step || (diagonal != step && previous[k - 1] < previous[k + 1])
                            ? diagonal + 1 : diagonal - 1
                        let previousOld = previous[offset + previousDiagonal]
                        let previousNew = previousOld - previousDiagonal
                        while old > previousOld, new > previousNew {
                            edits.append(.equal); old -= 1; new -= 1
                        }
                        if old == previousOld { edits.append(.insert); new -= 1 }
                        else { edits.append(.remove); old -= 1 }
                    }
                    while old > 0, new > 0 { edits.append(.equal); old -= 1; new -= 1 }
                    return edits.reversed()
                }
            }
        }
        return nil
    }

    private static func spans(_ edits: [Edit], offset: Int, original: [Token], proposal: [Token]) -> [Span] {
        var a = offset, b = offset, start: (Int, Int)?, spans: [Span] = []
        for edit in edits {
            switch edit {
            case .equal:
                if let (old, new) = start {
                    spans.append(Span(original: old..<a, proposal: new..<b)); start = nil
                }
                a += 1; b += 1
            case .remove:
                if start == nil { start = (a, b) }
                a += 1
            case .insert:
                if start == nil { start = (a, b) }
                b += 1
            }
        }
        if let (old, new) = start { spans.append(Span(original: old..<a, proposal: new..<b)) }
        var merged: [Span] = []
        for span in spans {
            if let previous = merged.last,
               original[previous.original.upperBound..<span.original.lowerBound].allSatisfy(\.whitespace),
               proposal[previous.proposal.upperBound..<span.proposal.lowerBound].allSatisfy(\.whitespace) {
                merged[merged.count - 1] = Span(original: previous.original.lowerBound..<span.original.upperBound,
                                                proposal: previous.proposal.lowerBound..<span.proposal.upperBound)
            } else { merged.append(span) }
        }
        return merged
    }

    private static func range(_ indices: Range<Int>, tokens: [Token], length: Int) -> NSRange {
        let start = indices.lowerBound < tokens.count ? tokens[indices.lowerBound].start : length
        let end = indices.upperBound < tokens.count ? tokens[indices.upperBound].start : length
        return NSRange(location: start, length: end - start)
    }
}
