import Foundation

/// Relations explicitly supplied by the corpus; `relation` preserves its source type.
public struct LexicalFamily: Codable, Sendable, Hashable {
    public var word: String
    public var relation: String

    public init(word: String, relation: String) {
        self.word = word
        self.relation = relation
    }
}

public struct LexicalCitation: Codable, Sendable, Hashable {
    public var text: String
    public var reference: String
    public var sourceURL: String?
    public var entryWord: String

    public init(text: String, reference: String, sourceURL: String? = nil, entryWord: String) {
        self.text = text
        self.reference = reference
        self.sourceURL = sourceURL
        self.entryWord = entryWord
    }
}

public struct LexicalCooccurrence: Codable, Sendable, Hashable {
    public var word: String
    public var count: Int
    public var examples: [String]

    public init(word: String, count: Int, examples: [String]) {
        self.word = word
        self.count = count
        self.examples = examples
    }
}

/// Counts describe the scope returned by the engine, not a general language frequency.
public struct LexicalDetails: Codable, Sendable, Hashable {
    public var word: String
    public var families: [LexicalFamily]
    public var citations: [LexicalCitation]
    public var cooccurrences: [LexicalCooccurrence]
    public var source: String
    public var license: String
    public var scope: String
    public var message: String?

    public init(word: String, families: [LexicalFamily], citations: [LexicalCitation],
                cooccurrences: [LexicalCooccurrence], source: String, license: String,
                scope: String, message: String? = nil) {
        self.word = word
        self.families = families
        self.citations = citations
        self.cooccurrences = cooccurrences
        self.source = source
        self.license = license
        self.scope = scope
        self.message = message
    }
}
