import SillageCore

struct SyntaxOutlineRow: Identifiable {
    let token: SyntaxToken
    let head: SyntaxToken?
    let depth: Int
    var id: Int { token.id }
}

/// Resolve every head once instead of searching the complete sentence for
/// every displayed token. Preserve source ordering and tolerate cycles/roots
/// missing from malformed input without recursing on the UI thread.
enum SyntaxOutline {
    static func rows(for tokens: [SyntaxToken]) -> [SyntaxOutlineRow] {
        var byID: [Int: SyntaxToken] = [:]
        for token in tokens where byID[token.id] == nil { byID[token.id] = token }
        let children = Dictionary(grouping: tokens, by: \.head)
        let roots = tokens.filter { $0.head == 0 || byID[$0.head] == nil }
        var visited = Set<Int>()
        var result: [SyntaxOutlineRow] = []
        result.reserveCapacity(tokens.count)
        for root in roots + tokens {
            var pending: [(SyntaxToken, Int)] = [(root, 0)]
            while let (token, depth) = pending.popLast() {
                guard visited.insert(token.id).inserted else { continue }
                result.append(SyntaxOutlineRow(token: token, head: byID[token.head], depth: depth))
                for child in (children[token.id] ?? []).reversed() where !visited.contains(child.id) {
                    pending.append((child, depth + 1))
                }
            }
        }
        return result
    }
}
