#if os(macOS)
import SwiftUI
import SillageCore

/// Owned by DictionaryView: requests have independent generations and never
/// write WorkspaceModel's ordinary search or selected word state.
@MainActor
final class AdvancedLexiconController: ObservableObject {
    @Published private(set) var search: ExplorerSearchResult?
    @Published private(set) var searchBusy = false
    @Published private(set) var searchError: String?
    @Published private(set) var profile: LexicalProfile?
    @Published private(set) var profileKey: String?
    @Published private(set) var profileBusy = false
    @Published private(set) var profileError: String?
    private var searchTask: Task<Void, Never>?
    private var profileTask: Task<Void, Never>?
    private var searchGeneration = UUID()
    private var profileGeneration = UUID()

    func clearSearch() {
        searchTask?.cancel()
        searchTask = nil
        searchGeneration = UUID()
        search = nil
        searchError = nil
        searchBusy = false
    }

    func explore(engine: EngineClient, query: String, mode: ExplorerMode, filters: ExplorerFilters) {
        searchTask?.cancel()
        let generation = UUID()
        searchGeneration = generation
        search = nil
        searchError = nil
        searchBusy = true
        searchTask = Task {
            do {
                let result = try await engine.exploreSearch(query: query, mode: mode.rawValue, filters: filters, limit: 80)
                guard !Task.isCancelled, generation == searchGeneration else { return }
                search = result
            } catch {
                guard !Task.isCancelled, generation == searchGeneration else { return }
                searchError = error.localizedDescription
            }
            searchBusy = false
        }
    }

    func invalidateProfile() {
        profileTask?.cancel()
        profileTask = nil
        profileGeneration = UUID()
        profile = nil
        profileKey = nil
        profileError = nil
        profileBusy = false
    }

    func loadProfile(engine: EngineClient, word: String, entryID: String?, key: String) {
        if profileKey == key, profileBusy || profile != nil { return }
        invalidateProfile()
        guard !word.isEmpty else { return }
        let generation = profileGeneration
        profileKey = key
        profileBusy = true
        profileTask = Task {
            do {
                let result = try await engine.lexicalProfile(word: word, entryID: entryID, limit: 40)
                guard !Task.isCancelled, generation == profileGeneration, profileKey == key else { return }
                profile = result
            } catch {
                guard !Task.isCancelled, generation == profileGeneration, profileKey == key else { return }
                profileError = error.localizedDescription
            }
            profileBusy = false
        }
    }
}

@MainActor
struct AdvancedSearchView: View {
    private static let domainNames = [
        "agriculture": "Agriculture", "anatomy": "Anatomie", "architecture": "Architecture",
        "astronomy": "Astronomie", "biology": "Biologie", "botany": "Botanique",
        "chemistry": "Chimie", "cuisine": "Cuisine", "law": "Droit", "geography": "Géographie",
        "geology": "Géologie", "history": "Histoire", "computing": "Informatique",
        "linguistic": "Linguistique", "mathematics": "Mathématiques", "medicine": "Médecine",
        "military": "Militaire", "mineralogy": "Minéralogie", "music": "Musique",
        "nautical": "Marine", "ornithology": "Ornithologie", "politics": "Politique",
        "religion": "Religion", "sports": "Sports", "zoology": "Zoologie"
    ]
    private static let categoryNames = ["noun": "nom commun", "name": "nom propre", "verb": "verbe",
        "adj": "adjectif", "adv": "adverbe", "pron": "pronom", "prep": "préposition", "conj": "conjonction"]
    let engine: EngineClient
    @ObservedObject var controller: AdvancedLexiconController
    let initialQuery: String
    let openWord: (String) -> Void
    @State private var query = ""
    @State private var mode: ExplorerMode = .prefix
    @State private var category = ""
    @State private var excludedCategory = ""
    @State private var register = ""
    @State private var domain = ""
    @State private var gender = ""
    @State private var number = ""
    @State private var required = ""
    @State private var excluded = ""
    @State private var excludeContains = ""
    @State private var definition = ""
    @State private var lemma = ""
    @State private var minLength = ""
    @State private var maxLength = ""
    @State private var minSyllables = ""
    @State private var maxSyllables = ""
    @State private var minBooks = ""
    @State private var maxBooks = ""
    @State private var minSubtitles = ""
    @State private var maxSubtitles = ""
    @State private var distance = 1
    @State private var exactAccents = false
    @State private var headwordsOnly = false
    @State private var composition = ""
    @State private var etymology = ""
    @State private var citation = ""
    @State private var validationError: String?
    @State private var submittedCriteria: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("Recherche avancée").font(.system(size: 25, design: .serif))
                Text("Combinez les critères avec « et ». Une valeur absente du corpus ne satisfait pas un filtre.")
                    .font(.system(size: 12)).foregroundStyle(.secondary)
                HStack {
                    Picker("Recherche", selection: $mode) {
                        ForEach(ExplorerMode.allCases) { item in Text(title(item)).tag(item) }
                    }.frame(maxWidth: 180)
                    TextField(mode == .phonetic ? "Code phonémique Lexique, ex. Sato" : "Mot ou termes de définition", text: $query)
                        .onSubmit(submit)
                }
                Text(modeHelp).font(.system(size: 11)).foregroundStyle(.secondary)
                GroupBox("Critères combinés") {
                    VStack(alignment: .leading, spacing: 12) {
                        Group {
                        HStack {
                            categoryPicker("Catégorie", selection: $category)
                            categoryPicker("Exclure", selection: $excludedCategory)
                        }
                        HStack {
                            Picker("Registre", selection: $register) {
                                Text("Tous").tag("")
                                ForEach(["familier", "argot", "vulgaire", "littéraire", "vieilli", "archaïque", "désuet", "rare", "soutenu", "péjoratif", "humoristique", "ironique"], id: \.self) { Text($0).tag($0) }
                            }
                            Picker("Domaine", selection: $domain) {
                                Text("Tous").tag("")
                                ForEach(Self.domainNames.keys.sorted(), id: \.self) { key in
                                    Text(Self.domainNames[key] ?? key).tag(key)
                                }
                            }
                        }
                        HStack {
                            Picker("Genre", selection: $gender) {
                                Text("Tous").tag(""); Text("Masculin").tag("m"); Text("Féminin").tag("f"); Text("Neutre").tag("n")
                            }
                            Picker("Nombre", selection: $number) {
                                Text("Tous").tag(""); Text("Singulier").tag("s"); Text("Pluriel").tag("p")
                            }
                        }
                        interval("Lettres", minimum: $minLength, maximum: $maxLength)
                        interval("Syllabes (Lexique)", minimum: $minSyllables, maximum: $maxSyllables)
                        interval("Livres, par million", minimum: $minBooks, maximum: $maxBooks)
                        interval("Sous-titres, par million", minimum: $minSubtitles, maximum: $maxSubtitles)
                        }
                        Group {
                        TextField("Lettres obligatoires (répétitions respectées)", text: $required)
                        TextField("Lettres exclues", text: $excluded)
                        TextField("Suite de caractères exclue", text: $excludeContains)
                        TextField("Termes dans la définition (tous requis)", text: $definition)
                        TextField("Lemme déclaré dans Lexique", text: $lemma)
                        HStack {
                            Toggle("Accents exacts", isOn: $exactAccents)
                            Toggle("Exclure les notices de flexion", isOn: $headwordsOnly)
                        }
                        triState("Composition", selection: $composition, yes: "Avec ponctuation ou espaces", no: "Lettres seules")
                        triState("Étymologie", selection: $etymology, yes: "Renseignée", no: "Absente")
                        triState("Citation référencée", selection: $citation, yes: "Présente", no: "Absente")
                        if mode == .nearby {
                            Picker("Distance maximale", selection: $distance) {
                                Text("0").tag(0); Text("1").tag(1); Text("2").tag(2)
                            }
                        }
                        }
                    }.padding(7)
                }
                HStack {
                    Button("Rechercher", action: submit).keyboardShortcut(.return, modifiers: [.command])
                    Button("Réinitialiser", action: reset).buttonStyle(.link)
                    if controller.searchBusy { ProgressView().controlSize(.small) }
                }
                if let error = validationError ?? controller.searchError {
                    Text(error).font(.system(size: 12)).foregroundStyle(.red).textSelection(.enabled)
                }
                if let criteria = submittedCriteria {
                    Text("Recherche lancée : " + criteria).font(.system(size: 11)).foregroundStyle(.secondary)
                }
                results
            }.controlSize(.small).font(.system(size: 12))
                .padding(20).frame(maxWidth: 760, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .leading)
        }.onAppear {
            controller.clearSearch()
            if query.isEmpty { query = initialQuery }
        }.onDisappear { controller.clearSearch() }
    }

    @ViewBuilder private var results: some View {
        if let result = controller.search {
            Divider()
            if let message = result.message { Text(message).foregroundStyle(.secondary) }
            if result.available {
                Text(result.truncated ? "\(result.words.count) premiers résultats ; affinez les critères pour voir les suivants." : "\(result.words.count) résultats affichés")
                    .foregroundStyle(.secondary)
                if result.words.isEmpty { Text("Aucun mot ne satisfait tous les critères dans les données installées.").foregroundStyle(.secondary) }
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(result.words, id: \.self) { word in
                        Button { openWord(word) } label: {
                            HStack {
                                Text(word).font(.system(size: 17, design: .serif))
                                Spacer()
                                Image(systemName: "chevron.right").font(.system(size: 10))
                            }.padding(.vertical, 8).contentShape(Rectangle())
                        }.buttonStyle(.plain).foregroundStyle(Color(red: 65/255, green: 79/255, blue: 124/255))
                        Divider()
                    }
                }
            }
            DisclosureGroup("Sources et portée") {
                Text(result.scope).padding(.top, 6)
                Text(result.source)
                Text(result.license)
            }.font(.system(size: 11)).foregroundStyle(.secondary).textSelection(.enabled)
        }
    }

    private func title(_ mode: ExplorerMode) -> String {
        switch mode {
        case .all: return "Critères seuls"
        case .exact: return "Mot exact"
        case .prefix: return "Commence par"
        case .contains: return "Contient"
        case .suffix: return "Finit par"
        case .pattern: return "Motif (*, ?)"
        case .anagram: return "Anagrammes"
        case .anagramWildcard: return "Anagrammes à jokers"
        case .rhyme: return "Rimes phonétiques"
        case .definitions: return "Définitions"
        case .homophones: return "Homophones"
        case .phonetic: return "Phonèmes Lexique"
        case .lemma: return "Flexions d’un lemme"
        case .nearby: return "Proximité (Lexique)"
        }
    }

    private var modeHelp: String {
        switch mode {
        case .phonetic: return "Code Lexique sensible à la casse, distinct de l’API : S = ch, E = è, @ = an, § = on. Cherche une transcription entière."
        case .homophones: return "Même transcription phonémique publiée dans Lexique ; la graphie du mot recherché est exclue."
        case .lemma: return "Lemme exact déclaré par Lexique, formes incluses ; aucune racine supposée."
        case .definitions: return "Tous les termes doivent figurer dans les définitions d’une même notice. Aucun opérateur, radical ou synonyme implicite."
        case .nearby: return "Vocabulaire de Lexique : insertions, suppressions ou substitutions, accents neutralisés. Distance de Levenshtein de 0 à 2, sans transposition ; mot de 2 à 32 caractères."
        case .rhyme: return "Dernière voyelle prononcée et consonnes suivantes des transcriptions sources. Ce critère n’analyse pas la versification."
        case .pattern: return "Mot entier : * remplace zéro ou plusieurs caractères, ? un caractère. Les crochets sont littéraux."
        case .anagramWildcard: return "Au plus deux ? ; chaque joker remplace une lettre de a à z. Les accents sont neutralisés et œ devient oe."
        default: return "Les filtres restent actifs jusqu’à Réinitialiser. Lettres : accents neutralisés, œ compte pour deux ; espaces et ponctuation exclus du décompte."
        }
    }

    private func categoryPicker(_ label: String, selection: Binding<String>) -> some View {
        Picker(label, selection: selection) {
            Text("Toutes").tag("")
            Text("Nom commun").tag("noun"); Text("Nom propre").tag("name")
            Text("Verbe").tag("verb"); Text("Adjectif").tag("adj")
            Text("Adverbe").tag("adv"); Text("Pronom").tag("pron")
            Text("Préposition").tag("prep"); Text("Conjonction").tag("conj")
        }
    }

    private func interval(_ title: String, minimum: Binding<String>, maximum: Binding<String>) -> some View {
        HStack {
            Text(title).frame(width: 155, alignment: .leading)
            TextField("Min.", text: minimum).accessibilityLabel(title + ", minimum")
            Text("à").foregroundStyle(.secondary)
            TextField("Max.", text: maximum).accessibilityLabel(title + ", maximum")
        }
    }

    private func triState(_ title: String, selection: Binding<String>, yes: String, no: String) -> some View {
        Picker(title, selection: selection) {
            Text("Indifférent").tag(""); Text(yes).tag("yes"); Text(no).tag("no")
        }
    }

    private func parsedInt(_ text: String, _ label: String) throws -> Int? {
        guard !text.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        guard let value = Int(text), (0...128).contains(value) else { throw FieldError.invalid(label + " : entier de 0 à 128 attendu.") }
        return value
    }

    private func parsedDouble(_ text: String, _ label: String) throws -> Double? {
        guard !text.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        guard let value = Double(text.replacingOccurrences(of: ",", with: ".")), value.isFinite, (0...1_000_000).contains(value) else {
            throw FieldError.invalid(label + " : nombre de 0 à 1 000 000 attendu.")
        }
        return value
    }

    private enum FieldError: LocalizedError {
        case invalid(String)
        var errorDescription: String? { switch self { case let .invalid(message): return message } }
    }

    private func submit() {
        do {
            var filters = ExplorerFilters()
            if !category.isEmpty { filters.partsOfSpeech = [category] }
            if !excludedCategory.isEmpty { filters.excludePartsOfSpeech = [excludedCategory] }
            if !register.isEmpty { filters.registers = [register] }
            if !domain.isEmpty { filters.domains = [domain] }
            if !gender.isEmpty { filters.genders = [gender] }
            if !number.isEmpty { filters.numbers = [number] }
            filters.minLength = try parsedInt(minLength, "Longueur minimale")
            filters.maxLength = try parsedInt(maxLength, "Longueur maximale")
            filters.minSyllables = try parsedInt(minSyllables, "Syllabes minimales")
            filters.maxSyllables = try parsedInt(maxSyllables, "Syllabes maximales")
            filters.minBooksFrequency = try parsedDouble(minBooks, "Fréquence livres minimale")
            filters.maxBooksFrequency = try parsedDouble(maxBooks, "Fréquence livres maximale")
            filters.minSubtitlesFrequency = try parsedDouble(minSubtitles, "Fréquence sous-titres minimale")
            filters.maxSubtitlesFrequency = try parsedDouble(maxSubtitles, "Fréquence sous-titres maximale")
            if !required.isEmpty { filters.requiredLetters = required }
            if !excluded.isEmpty { filters.excludedLetters = excluded }
            if !excludeContains.isEmpty { filters.excludeContains = excludeContains }
            if !definition.isEmpty { filters.definition = definition }
            if !lemma.isEmpty { filters.lemma = lemma }
            if mode == .nearby { filters.maxDistance = distance }
            if exactAccents { filters.exactAccents = true }
            if headwordsOnly { filters.headwordsOnly = true }
            if !composition.isEmpty { filters.multiword = composition == "yes" }
            if !etymology.isEmpty { filters.hasEtymology = etymology == "yes" }
            if !citation.isEmpty { filters.hasCitation = citation == "yes" }
            validationError = nil
            let fields = [("catégorie", Self.categoryNames[category] ?? category),
                          ("catégorie exclue", Self.categoryNames[excludedCategory] ?? excludedCategory), ("registre", register),
                          ("domaine", Self.domainNames[domain] ?? domain),
                          ("genre", ["m":"masculin", "f":"féminin", "n":"neutre"][gender] ?? gender),
                          ("nombre", ["s":"singulier", "p":"pluriel"][number] ?? number), ("lettres requises", required),
                          ("lettres exclues", excluded), ("suite exclue", excludeContains), ("définition", definition),
                          ("lemme", lemma), ("longueur min.", minLength), ("longueur max.", maxLength),
                          ("syllabes min.", minSyllables), ("syllabes max.", maxSyllables),
                          ("livres min./million", minBooks), ("livres max./million", maxBooks),
                          ("sous-titres min./million", minSubtitles), ("sous-titres max./million", maxSubtitles)]
            var applied = fields.filter { !$0.1.isEmpty }.map { $0.0 + " : " + $0.1 }
            if exactAccents { applied.append("accents exacts") }
            if headwordsOnly { applied.append("notices de flexion exclues") }
            if !composition.isEmpty { applied.append(composition == "yes" ? "ponctuation ou espaces" : "lettres seules") }
            if !etymology.isEmpty { applied.append(etymology == "yes" ? "étymologie renseignée" : "étymologie absente") }
            if !citation.isEmpty { applied.append(citation == "yes" ? "citation présente" : "citation absente") }
            if mode == .nearby { applied.append("distance ≤ \(distance)") }
            submittedCriteria = ([title(mode) + (query.isEmpty ? "" : " « \(query) »")] + applied).joined(separator: " ; ")
            controller.explore(engine: engine, query: query, mode: mode, filters: filters)
        } catch {
            controller.clearSearch()
            submittedCriteria = nil
            validationError = error.localizedDescription
        }
    }

    private func reset() {
        query = ""; mode = .all; category = ""; excludedCategory = ""; register = ""; domain = ""
        gender = ""; number = ""; required = ""; excluded = ""; excludeContains = ""; definition = ""; lemma = ""
        minLength = ""; maxLength = ""; minSyllables = ""; maxSyllables = ""; minBooks = ""; maxBooks = ""
        minSubtitles = ""; maxSubtitles = ""; exactAccents = false; headwordsOnly = false
        composition = ""; etymology = ""; citation = ""; distance = 1; validationError = nil
        submittedCriteria = nil
        controller.clearSearch()
    }
}
#endif
