import Foundation

public struct SyntaxResult: Codable, Sendable, Hashable {
    public var available: Bool
    public var engine: String
    public var model: String?
    public var message: String?
    public var sentences: [SyntaxSentence]

    public init(available: Bool, engine: String, model: String? = nil,
                message: String? = nil, sentences: [SyntaxSentence] = []) {
        self.available = available
        self.engine = engine
        self.model = model
        self.message = message
        self.sentences = sentences
    }
}

public struct SyntaxSentence: Codable, Sendable, Hashable, Identifiable {
    public var id: Int
    public var start: Int
    public var length: Int
    public var text: String
    public var tokens: [SyntaxToken]

    public init(id: Int, start: Int, length: Int, text: String, tokens: [SyntaxToken] = []) {
        self.id = id
        self.start = start
        self.length = length
        self.text = text
        self.tokens = tokens
    }

    public var range: TextRange { TextRange(start: start, length: length) }
}

/// Token IDs and heads are local to the sentence; head 0 denotes the root.
/// Optional source ranges use UTF-16 units in the unchanged original text.
public struct SyntaxToken: Codable, Sendable, Hashable, Identifiable {
    public var id: Int
    public var form: String
    public var lemma: String
    public var upos: String
    public var xpos: String
    public var features: String
    public var head: Int
    public var relation: String
    public var start: Int?
    public var length: Int?

    public init(id: Int, form: String, lemma: String, upos: String, xpos: String,
                features: String, head: Int, relation: String,
                start: Int? = nil, length: Int? = nil) {
        self.id = id
        self.form = form
        self.lemma = lemma
        self.upos = upos
        self.xpos = xpos
        self.features = features
        self.head = head
        self.relation = relation
        self.start = start
        self.length = length
    }

    public var range: TextRange? {
        guard let start, let length, start >= 0, length > 0,
              start <= Int.max - length else { return nil }
        return TextRange(start: start, length: length)
    }

    public var partOfSpeechLabel: String {
        Self.partsOfSpeech[upos] ?? upos
    }

    public var relationLabel: String {
        if let label = Self.relations[relation] { return label }
        let base = String(relation.split(separator: ":").first ?? Substring(relation))
        return Self.relations[base].map { "\($0) (\(relation))" } ?? relation
    }

    public var featureLabels: [String] {
        guard features != "_", !features.isEmpty else { return [] }
        return features.split(separator: "|").map { feature in
            let pair = feature.split(separator: "=", maxSplits: 1).map(String.init)
            guard pair.count == 2 else { return String(feature) }
            let key = Self.featureNames[pair[0]] ?? pair[0]
            let values = pair[1].split(separator: ",").map { value in
                Self.featureValues["\(pair[0])=\(value)"] ?? String(value)
            }
            return "\(key) : \(values.joined(separator: ", "))"
        }
    }

    private static let partsOfSpeech = [
        "ADJ": "Adjectif", "ADP": "Préposition", "ADV": "Adverbe",
        "AUX": "Auxiliaire", "CCONJ": "Conjonction de coordination",
        "DET": "Déterminant", "INTJ": "Interjection", "NOUN": "Nom commun",
        "NUM": "Numéral", "PART": "Particule", "PRON": "Pronom",
        "PROPN": "Nom propre", "PUNCT": "Ponctuation",
        "SCONJ": "Conjonction de subordination", "SYM": "Symbole",
        "VERB": "Verbe", "SPACE": "Espace", "X": "Autre", "_": "Non renseigné"
    ]
    private static let relations = [
        "root": "Racine de la phrase", "nsubj": "Sujet", "nsubj:pass": "Sujet du passif",
        "csubj": "Proposition sujet", "csubj:pass": "Proposition sujet du passif",
        "obj": "Complément d’objet direct", "iobj": "Complément d’objet indirect",
        "obl": "Complément oblique", "obl:agent": "Complément d’agent",
        "obl:arg": "Complément oblique régi", "obl:mod": "Complément circonstanciel",
        "ccomp": "Proposition complétive", "xcomp": "Complément prédicatif ouvert",
        "advcl": "Subordonnée circonstancielle", "acl": "Proposition liée au nom",
        "acl:relcl": "Proposition relative", "amod": "Épithète",
        "advmod": "Modificateur adverbial", "nmod": "Complément du nom",
        "nummod": "Modificateur numéral", "appos": "Apposition", "det": "Déterminant",
        "case": "Marqueur de cas / préposition", "mark": "Marqueur de subordination",
        "aux": "Auxiliaire", "aux:pass": "Auxiliaire du passif", "cop": "Copule",
        "cc": "Coordonnant", "conj": "Élément coordonné", "fixed": "Expression figée",
        "flat": "Expression sans hiérarchie", "flat:name": "Élément de nom propre",
        "flat:foreign": "Expression étrangère", "compound": "Mot composé",
        "expl": "Élément explétif", "expl:subj": "Sujet explétif",
        "expl:comp": "Complément explétif", "expl:pass": "Marqueur du passif",
        "dislocated": "Élément détaché", "discourse": "Marqueur discursif",
        "parataxis": "Proposition juxtaposée", "punct": "Ponctuation",
        "dep": "Dépendance non précisée", "orphan": "Élément orphelin",
        "goeswith": "Fragment de mot", "reparandum": "Reprise / correction", "_": "Non renseignée"
    ]
    private static let featureNames = [
        "Gender": "Genre", "Number": "Nombre", "Person": "Personne", "Mood": "Mode",
        "Tense": "Temps", "VerbForm": "Forme verbale", "Voice": "Voix",
        "PronType": "Type de pronom / déterminant", "Definite": "Définitude",
        "NumType": "Type de numéral", "Degree": "Degré", "Poss": "Possessif",
        "Reflex": "Réfléchi", "Polarity": "Polarité", "Abbr": "Abréviation",
        "Foreign": "Étranger", "Typo": "Graphie atypique", "SpaceAfter": "Espace après"
    ]
    private static let featureValues = [
        "Gender=Masc": "masculin", "Gender=Fem": "féminin", "Number=Sing": "singulier",
        "Number=Plur": "pluriel", "Person=1": "1re", "Person=2": "2e", "Person=3": "3e",
        "Mood=Ind": "indicatif", "Mood=Sub": "subjonctif", "Mood=Cnd": "conditionnel",
        "Mood=Imp": "impératif", "Tense=Pres": "présent", "Tense=Past": "passé",
        "Tense=Imp": "imparfait", "Tense=Fut": "futur", "Tense=Pqp": "plus-que-parfait",
        "VerbForm=Fin": "conjuguée", "VerbForm=Inf": "infinitif",
        "VerbForm=Part": "participe", "VerbForm=Ger": "gérondif", "Voice=Pass": "passive",
        "Voice=Act": "active", "Definite=Def": "défini", "Definite=Ind": "indéfini",
        "PronType=Art": "article", "PronType=Dem": "démonstratif", "PronType=Prs": "personnel",
        "PronType=Rel": "relatif", "PronType=Int": "interrogatif", "PronType=Ind": "indéfini",
        "PronType=Neg": "négatif", "PronType=Tot": "totalisant", "NumType=Card": "cardinal",
        "NumType=Ord": "ordinal", "Degree=Cmp": "comparatif", "Degree=Sup": "superlatif",
        "Degree=Pos": "positif", "Poss=Yes": "oui", "Reflex=Yes": "oui",
        "Abbr=Yes": "oui", "Foreign=Yes": "oui", "Typo=Yes": "oui",
        "Polarity=Neg": "négative", "Polarity=Pos": "positive", "SpaceAfter=No": "non"
    ]
}
