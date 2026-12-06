import Foundation

public enum IssueCategory: String, Codable, Sendable, Hashable, CaseIterable {
    case spelling, grammar, typography, style, repetition, inclusive

    public var label: String {
        switch self {
        case .spelling: return "Orthographe"
        case .grammar: return "Grammaire"
        case .typography: return "Typographie"
        case .style: return "Style"
        case .repetition: return "Répétitions"
        case .inclusive: return "Écriture inclusive"
        }
    }
}

public enum IssueSeverity: String, Codable, Sendable, Hashable, CaseIterable {
    case error, warning, info

    public var label: String {
        switch self {
        case .error: return "Erreur"
        case .warning: return "Avertissement"
        case .info: return "Information"
        }
    }
}

/// Offsets and lengths are UTF-16 code units, matching NSTextView and NSRange.
public struct TextRange: Codable, Sendable, Hashable {
    public var start: Int
    public var length: Int

    public init(start: Int, length: Int) {
        self.start = start
        self.length = length
    }

    public init(_ range: NSRange) {
        self.init(start: range.location, length: range.length)
    }

    public var nsRange: NSRange { NSRange(location: start, length: length) }
}

public struct WritingIssue: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var ruleID: String
    public var category: IssueCategory
    public var severity: IssueSeverity
    public var start: Int
    public var length: Int
    public var message: String
    public var explanation: String
    public var suggestions: [String]
    public var source: String
    public var guideID: String?

    public init(id: String = UUID().uuidString, ruleID: String, category: IssueCategory = .grammar,
                severity: IssueSeverity = .warning, start: Int, length: Int, message: String,
                explanation: String = "", suggestions: [String] = [], source: String = "",
                guideID: String? = nil) {
        self.id = id
        self.ruleID = ruleID
        self.category = category
        self.severity = severity
        self.start = start
        self.length = length
        self.message = message
        self.explanation = explanation
        self.suggestions = suggestions
        self.source = source
        self.guideID = guideID
    }

    public var range: TextRange {
        get { TextRange(start: start, length: length) }
        set { start = newValue.start; length = newValue.length }
    }

    public var nsRange: NSRange { range.nsRange }
}

public struct TextStatistics: Codable, Sendable, Hashable {
    public var characters: Int
    public var charactersWithoutSpaces: Int
    public var words: Int
    public var sentences: Int
    public var paragraphs: Int
    public var readingMinutes: Double
    public var averageSentenceLength: Double
    public var readability: Double
    public var uniqueWords: Int
    public var lexicalDiversity: Double

    public init(characters: Int = 0, charactersWithoutSpaces: Int = 0, words: Int = 0,
                sentences: Int = 0, paragraphs: Int = 0, readingMinutes: Double = 0,
                averageSentenceLength: Double = 0, readability: Double = 0,
                uniqueWords: Int = 0, lexicalDiversity: Double = 0) {
        self.characters = characters
        self.charactersWithoutSpaces = charactersWithoutSpaces
        self.words = words
        self.sentences = sentences
        self.paragraphs = paragraphs
        self.readingMinutes = readingMinutes
        self.averageSentenceLength = averageSentenceLength
        self.readability = readability
        self.uniqueWords = uniqueWords
        self.lexicalDiversity = lexicalDiversity
    }
}

public struct Repetition: Codable, Sendable, Hashable {
    public var word: String
    public var count: Int
    public var ranges: [TextRange]

    public init(word: String, count: Int = 0, ranges: [TextRange] = []) {
        self.word = word
        self.count = count
        self.ranges = ranges
    }
}

public struct EngineInfo: Codable, Sendable, Hashable {
    public var name: String
    public var version: String
    public var available: Bool
    public var message: String?

    public init(name: String = "Grammalecte", version: String = "", available: Bool = false,
                message: String? = nil) {
        self.name = name
        self.version = version
        self.available = available
        self.message = message
    }
}

public struct AnalysisResult: Codable, Sendable, Hashable {
    public var issues: [WritingIssue]
    public var statistics: TextStatistics
    public var repetitions: [Repetition]
    public var engine: EngineInfo

    public init(issues: [WritingIssue] = [], statistics: TextStatistics = .init(),
                repetitions: [Repetition] = [], engine: EngineInfo = .init()) {
        self.issues = issues
        self.statistics = statistics
        self.repetitions = repetitions
        self.engine = engine
    }
}

public struct WordForm: Codable, Sendable, Hashable {
    public var form: String
    public var tags: [String]

    public init(form: String, tags: [String] = []) {
        self.form = form
        self.tags = tags
    }
}

public struct LexicalEntry: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var word: String
    public var partOfSpeech: String
    public var gender: String?
    public var pronunciation: String?
    public var definitions: [String]
    public var examples: [String]
    public var synonyms: [String]
    public var antonyms: [String]
    public var etymology: String?
    public var related: [String]
    public var forms: [WordForm]
    public var source: String
    public var sourceURL: String?
    public var license: String

    public init(id: String = UUID().uuidString, word: String, partOfSpeech: String = "",
                gender: String? = nil, pronunciation: String? = nil, definitions: [String] = [],
                examples: [String] = [], synonyms: [String] = [], antonyms: [String] = [],
                etymology: String? = nil, related: [String] = [], forms: [WordForm] = [],
                source: String = "", sourceURL: String? = nil, license: String = "") {
        self.id = id
        self.word = word
        self.partOfSpeech = partOfSpeech
        self.gender = gender
        self.pronunciation = pronunciation
        self.definitions = definitions
        self.examples = examples
        self.synonyms = synonyms
        self.antonyms = antonyms
        self.etymology = etymology
        self.related = related
        self.forms = forms
        self.source = source
        self.sourceURL = sourceURL
        self.license = license
    }
}

public struct LookupResult: Codable, Sendable, Hashable {
    public var entries: [LexicalEntry]
    public var source: String
    public var totalEntries: Int

    public init(entries: [LexicalEntry] = [], source: String = "", totalEntries: Int = 0) {
        self.entries = entries
        self.source = source
        self.totalEntries = totalEntries
    }
}

public struct SearchResult: Codable, Sendable, Hashable {
    public var words: [String]
    public var totalEntries: Int

    public init(words: [String] = [], totalEntries: Int = 0) {
        self.words = words
        self.totalEntries = totalEntries
    }
}

public struct ConjugationForm: Codable, Sendable, Hashable {
    public var pronoun: String
    public var form: String

    public init(pronoun: String, form: String) {
        self.pronoun = pronoun
        self.form = form
    }
}

public struct ConjugationTable: Codable, Sendable, Hashable {
    public var mood: String
    public var tense: String
    public var forms: [ConjugationForm]

    public init(mood: String, tense: String, forms: [ConjugationForm] = []) {
        self.mood = mood
        self.tense = tense
        self.forms = forms
    }
}

public struct ConjugationResult: Codable, Sendable, Hashable {
    public var verb: String
    public var tables: [ConjugationTable]
    public var source: String

    public init(verb: String, tables: [ConjugationTable] = [], source: String = "") {
        self.verb = verb
        self.tables = tables
        self.source = source
    }
}

public struct GuideArticle: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var title: String
    public var category: String
    public var summary: String
    public var body: String
    public var examples: [String]

    public init(id: String, title: String, category: String = "", summary: String = "",
                body: String = "", examples: [String] = []) {
        self.id = id
        self.title = title
        self.category = category
        self.summary = summary
        self.body = body
        self.examples = examples
    }
}

public struct GuidesResult: Codable, Sendable, Hashable {
    public var articles: [GuideArticle]

    public init(articles: [GuideArticle] = []) { self.articles = articles }
}

public struct LexiconStatus: Codable, Sendable, Hashable {
    public var entries: Int
    public var path: String
    public var source: String

    public init(entries: Int = 0, path: String = "", source: String = "") {
        self.entries = entries
        self.path = path
        self.source = source
    }
}

public struct RewriteStatus: Codable, Sendable, Hashable {
    public var available: Bool
    public var model: String?
    public var message: String?

    public init(available: Bool = false, model: String? = nil, message: String? = nil) {
        self.available = available
        self.model = model
        self.message = message
    }
}

public struct EngineStatus: Codable, Sendable, Hashable {
    public var engine: EngineInfo
    public var lexicon: LexiconStatus
    public var rewrite: RewriteStatus

    public init(engine: EngineInfo = .init(), lexicon: LexiconStatus = .init(),
                rewrite: RewriteStatus = .init()) {
        self.engine = engine
        self.lexicon = lexicon
        self.rewrite = rewrite
    }
}

public struct AnalysisOptions: Codable, Sendable, Hashable {
    public var language: String
    public var reform1990: Bool
    public var checkStyle: Bool
    public var checkTypography: Bool
    public var ignoredWords: [String]
    public var ignoredRules: [String]

    public init(language: String = "fr", reform1990: Bool = false, checkStyle: Bool = true,
                checkTypography: Bool = true, ignoredWords: [String] = [], ignoredRules: [String] = []) {
        self.language = language
        self.reform1990 = reform1990
        self.checkStyle = checkStyle
        self.checkTypography = checkTypography
        self.ignoredWords = ignoredWords
        self.ignoredRules = ignoredRules
    }
}

public struct RewriteResult: Codable, Sendable, Hashable {
    public var text: String
    public var model: String
    public var local: Bool

    public init(text: String, model: String, local: Bool = true) {
        self.text = text
        self.model = model
        self.local = local
    }
}
