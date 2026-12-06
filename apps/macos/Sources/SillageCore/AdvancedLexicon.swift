import Foundation

public enum ExplorerMode: String, Codable, CaseIterable, Sendable, Identifiable {
    case all, exact, prefix, contains, suffix, pattern, anagram
    case anagramWildcard = "anagram_wildcard"
    case rhyme, definitions, homophones, phonetic, lemma, nearby

    public var id: String { rawValue }
}

/// Non-nil criteria are combined with AND; values inside one list use OR.
/// Frequencies are occurrences per million, never percentages or historical estimates.
public struct ExplorerFilters: Codable, Sendable, Hashable {
    public var partsOfSpeech: [String]?
    public var excludePartsOfSpeech: [String]?
    public var registers: [String]?
    public var domains: [String]?
    public var genders: [String]?
    public var numbers: [String]?
    public var minLength: Int?
    public var maxLength: Int?
    public var minSyllables: Int?
    public var maxSyllables: Int?
    public var minBooksFrequency: Double?
    public var maxBooksFrequency: Double?
    public var minSubtitlesFrequency: Double?
    public var maxSubtitlesFrequency: Double?
    public var requiredLetters: String?
    public var excludedLetters: String?
    public var excludeContains: String?
    public var definition: String?
    public var lemma: String?
    public var maxDistance: Int?
    public var headwordsOnly: Bool?
    public var multiword: Bool?
    public var exactAccents: Bool?
    public var hasEtymology: Bool?
    public var hasCitation: Bool?

    public init() {}
}

public struct ExploreSearchParameters: Codable, Sendable {
    public var query: String
    public var mode: String
    public var filters: ExplorerFilters
    public var limit: Int

    public init(query: String, mode: String = "prefix", filters: ExplorerFilters = .init(), limit: Int = 60) {
        self.query = query
        self.mode = mode
        self.filters = filters
        self.limit = limit
    }
}

public struct ExplorerSearchResult: Codable, Sendable, Hashable {
    public var words: [String]
    public var source: String
    public var license: String
    public var scope: String
    public var message: String?
    public var available: Bool
    public var truncated: Bool
    /// Size of the indexed dictionary, not a hit count.
    public var totalEntries: Int

    public init(words: [String], source: String, license: String, scope: String,
                message: String? = nil, available: Bool, truncated: Bool, totalEntries: Int) {
        self.words = words; self.source = source; self.license = license; self.scope = scope
        self.message = message; self.available = available; self.truncated = truncated; self.totalEntries = totalEntries
    }
}

public struct LexicalProfileParameters: Codable, Sendable {
    public var word: String
    public var entryID: String?
    public var limit: Int

    public init(word: String, entryID: String? = nil, limit: Int = 40) {
        self.word = word
        self.entryID = entryID
        self.limit = limit
    }
}

public struct LexicalProfileChoice: Codable, Sendable, Hashable {
    public var entryID: String
    public var word: String
    public var partOfSpeech: String

    public init(entryID: String, word: String, partOfSpeech: String) {
        self.entryID = entryID; self.word = word; self.partOfSpeech = partOfSpeech
    }
}

/// A date mentioned by a source. `uncertain` means the link to a word's actual
/// first use has not been established, even if the reference gives an exact year.
public struct LexicalDateMention: Codable, Sendable, Hashable {
    public var label: String
    public var startYear: Int?
    public var endYear: Int?
    public var precision: String
    public var uncertain: Bool
    public var role: String

    public init(label: String, startYear: Int? = nil, endYear: Int? = nil,
                precision: String, uncertain: Bool, role: String) {
        self.label = label; self.startYear = startYear; self.endYear = endYear
        self.precision = precision; self.uncertain = uncertain; self.role = role
    }
}

public struct LexicalHistoryEvidence: Codable, Sendable, Hashable {
    public var kind: String
    public var text: String
    public var reference: String
    /// Article transmitting the evidence; not necessarily a digitized original work.
    public var sourceURL: String
    /// An explicit original URL retained from the reference, when supplied.
    public var originalURL: String?
    public var dates: [LexicalDateMention]
    public var senseIndex: Int?

    public init(kind: String, text: String, reference: String, sourceURL: String,
                originalURL: String? = nil, dates: [LexicalDateMention] = [], senseIndex: Int? = nil) {
        self.kind = kind; self.text = text; self.reference = reference; self.sourceURL = sourceURL
        self.originalURL = originalURL; self.dates = dates; self.senseIndex = senseIndex
    }
}

public struct LexicalProfileMeaning: Codable, Sendable, Hashable {
    public var senseIndex: Int
    public var definitions: [String]
    public var registers: [String]
    public var labels: [String]

    public init(senseIndex: Int, definitions: [String], registers: [String] = [], labels: [String] = []) {
        self.senseIndex = senseIndex; self.definitions = definitions; self.registers = registers; self.labels = labels
    }
}

public struct LexicalCorpusFrequency: Codable, Sendable, Hashable {
    public var word: String
    public var lemma: String
    public var partOfSpeech: String
    public var gender: String?
    public var number: String?
    /// Lexique's case-sensitive phoneme encoding (not IPA).
    public var phonetic: String
    public var syllables: Int?
    public var booksPerMillion: Double?
    public var subtitlesPerMillion: Double?
    public var lemmaBooksPerMillion: Double?
    public var lemmaSubtitlesPerMillion: Double?
    public var sourceURL: String
    public var license: String
    public var scope: String

    public init(word: String, lemma: String, partOfSpeech: String, gender: String? = nil, number: String? = nil,
                phonetic: String, syllables: Int? = nil, booksPerMillion: Double? = nil,
                subtitlesPerMillion: Double? = nil, lemmaBooksPerMillion: Double? = nil,
                lemmaSubtitlesPerMillion: Double? = nil, sourceURL: String, license: String, scope: String) {
        self.word = word; self.lemma = lemma; self.partOfSpeech = partOfSpeech; self.gender = gender; self.number = number
        self.phonetic = phonetic; self.syllables = syllables; self.booksPerMillion = booksPerMillion
        self.subtitlesPerMillion = subtitlesPerMillion; self.lemmaBooksPerMillion = lemmaBooksPerMillion
        self.lemmaSubtitlesPerMillion = lemmaSubtitlesPerMillion; self.sourceURL = sourceURL
        self.license = license; self.scope = scope
    }
}

public struct LexicalProfile: Codable, Sendable, Hashable {
    public var word: String
    public var selectedEntryID: String?
    public var choices: [LexicalProfileChoice]
    public var history: [LexicalHistoryEvidence]
    public var meanings: [LexicalProfileMeaning]
    public var frequencies: [LexicalCorpusFrequency]
    public var source: String
    public var license: String
    public var scope: String
    public var message: String?

    public init(word: String, selectedEntryID: String? = nil, choices: [LexicalProfileChoice] = [],
                history: [LexicalHistoryEvidence] = [], meanings: [LexicalProfileMeaning] = [],
                frequencies: [LexicalCorpusFrequency] = [], source: String, license: String,
                scope: String, message: String? = nil) {
        self.word = word; self.selectedEntryID = selectedEntryID; self.choices = choices; self.history = history
        self.meanings = meanings; self.frequencies = frequencies; self.source = source; self.license = license
        self.scope = scope; self.message = message
    }
}
