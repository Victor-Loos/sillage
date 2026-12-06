import Foundation

public enum SyntaxValidationError: Error, LocalizedError {
    case invalidStructure
    public var errorDescription: String? { "La structure syntaxique ou ses plages ne correspondent pas au texte soumis." }
}

extension SyntaxResult {
    /// Validate source positions and acyclic, sentence-local dependency heads.
    /// Unaligned expanded tokens remain valid but cannot select source text.
    public func validateStructure(in text: String) throws {
        let units = Array(text.utf16)
        guard sentences.count <= 512, available || sentences.isEmpty else { throw SyntaxValidationError.invalidStructure }
        var sentenceIDs = Set<Int>()
        var totalTokens = 0
        var sentenceEnd = 0
        func valid(_ start: Int, _ length: Int) -> Bool {
            guard start >= 0, length > 0, start <= units.count, length <= units.count - start else { return false }
            let end = start + length
            return !(0xDC00...0xDFFF).contains(units[start]) &&
                (end == units.count || !(0xDC00...0xDFFF).contains(units[end]))
        }
        for sentence in sentences {
            guard sentence.id >= 0, sentenceIDs.insert(sentence.id).inserted,
                  valid(sentence.start, sentence.length),
                  sentence.start >= sentenceEnd,
                  units[sentence.start..<sentence.start + sentence.length].elementsEqual(sentence.text.utf16) else {
                throw SyntaxValidationError.invalidStructure
            }
            sentenceEnd = sentence.start + sentence.length
            totalTokens += sentence.tokens.count
            guard totalTokens <= 4_000 else { throw SyntaxValidationError.invalidStructure }
            var heads: [Int: Int] = [:]
            for token in sentence.tokens {
                guard token.id > 0, token.head >= 0, heads[token.id] == nil else { throw SyntaxValidationError.invalidStructure }
                heads[token.id] = token.head
                switch (token.start, token.length) {
                case (nil, nil): break
                case let (start?, length?):
                    guard valid(start, length), start >= sentence.start,
                          start + length <= sentenceEnd,
                          units[start..<start + length].elementsEqual(token.form.utf16) else { throw SyntaxValidationError.invalidStructure }
                default: throw SyntaxValidationError.invalidStructure
                }
            }
            var resolved: Set<Int> = [0]
            for id in heads.keys {
                var current = id
                var trail = Set<Int>()
                while !resolved.contains(current) {
                    guard trail.insert(current).inserted, let head = heads[current] else { throw SyntaxValidationError.invalidStructure }
                    current = head
                }
                resolved.formUnion(trail)
            }
        }
    }
}
