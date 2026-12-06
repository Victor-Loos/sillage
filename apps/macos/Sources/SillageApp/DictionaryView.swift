#if os(macOS)
import AppKit
import SwiftUI
import SillageCore

private enum LexicalStyle {
    static let blueSidebar = Color(red: 65 / 255, green: 79 / 255, blue: 124 / 255)
    static let paper = Color(nsColor: .textBackgroundColor)
    static let articleFont = Font.system(size: 17, design: .serif)
}

private struct EntryLabelKey: Hashable {
    let word: String
    let partOfSpeech: String
    let gender: String?
    init(_ entry: LexicalEntry) {
        word = entry.word; partOfSpeech = entry.partOfSpeech; gender = entry.gender
    }
}

private enum LexicalSection: String, CaseIterable, Identifiable {
    case definitions = "Définitions", synonyms = "Synonymes", antonyms = "Antonymes"
    case related = "Mots liés", conjugation = "Conjugaison", etymology = "Étymologie"
    case examples = "Exemples", forms = "Formes"
    case cooccurrences = "Cooccurrences", citations = "Citations", family = "Famille"
    case matches = "Recherche", rhymes = "Rimes", anagrams = "Anagrammes"
    case advanced = "Recherche avancée", history = "Histoire et fréquences"

    var id: String { rawValue }
    var isSearch: Bool { self == .matches || self == .rhymes || self == .anagrams }
    var isLexicalDetails: Bool { self == .cooccurrences || self == .citations || self == .family }
    var articleHeading: String {
        switch self {
        case .conjugation: return "Conjugaison de"
        case .etymology: return "Étymologie de"
        case .related: return "Mots liés à"
        case .forms: return "Formes de"
        default: return rawValue + " de"
        }
    }
}

/// Counts and previews always describe the supplied corpus, never a synthetic sample.
@MainActor
private struct LexicalRailRow: View {
    let title: String
    let count: Int?
    let preview: String
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Text(title).font(.system(size: 12, weight: .semibold))
                    Spacer(minLength: 0)
                    Text(count.map { String($0) } ?? "-")
                        .font(.system(size: 10)).monospacedDigit()
                        .foregroundStyle(.white.opacity(0.8))
                }
                Text(preview).font(.system(size: 10)).lineSpacing(1)
                    .foregroundStyle(.white.opacity(0.82))
                    .lineLimit(2).frame(maxWidth: .infinity, alignment: .leading)
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 8).padding(.vertical, 7)
            .frame(maxWidth: .infinity, minHeight: 55, alignment: .leading)
            .background(selected ? Color.white.opacity(0.19) : Color.clear,
                        in: RoundedRectangle(cornerRadius: 4))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityLabel(title + (count.map { ", \($0)" } ?? ""))
        .accessibilityValue(preview)
    }
}

@MainActor
struct DictionaryView: View {
    @ObservedObject var model: WorkspaceModel
    @State private var section: LexicalSection = .definitions
    @State private var selectedEntryID: String?
    @State private var conjugationEntryID: String?
    @State private var showsSuggestions = false
    @StateObject private var advanced = AdvancedLexiconController()
    @FocusState private var searchFocused: Bool

    private var selectedEntry: LexicalEntry? {
        model.entries.first { $0.id == selectedEntryID } ?? model.entries.first
    }

    private var lexicalRequestKey: String {
        "\(model.lookupGeneration):\(model.lookupBusy):\(selectedEntry?.id ?? ""):\(selectedEntry?.word ?? model.lookupWord)"
    }

    private var currentLexicalDetails: LexicalDetails? {
        guard model.lexicalDetailsWord == (selectedEntry?.word ?? model.lookupWord),
              model.lexicalDetailsEntryID == selectedEntry?.id, !model.lookupBusy else { return nil }
        return model.lexicalDetails
    }

    var body: some View {
        HSplitView {
            dictionaryRail.frame(minWidth: 150, idealWidth: 160, maxWidth: 180)
            VStack(spacing: 0) {
                searchBar
                Divider()
                if model.entries.count > 1, !section.isSearch, section != .advanced { entryTabs; Divider() }
                HSplitView {
                    article.frame(minWidth: 320, maxWidth: .infinity, maxHeight: .infinity)
                    precisions.frame(minWidth: 200, idealWidth: 230, maxWidth: 280)
                }
            }.frame(minWidth: 521, maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(LexicalStyle.paper)
        .onChange(of: lexicalRequestKey, initial: true) { _, _ in
            loadLexicalDetails()
            advanced.invalidateProfile()
            if section == .history { loadProfile() }
        }
        .onChange(of: model.lookupGeneration) { _, _ in
            section = .definitions
            selectedEntryID = nil
            conjugationEntryID = nil
            showsSuggestions = false
        }
        .onChange(of: selectedEntry?.id) { _, _ in
            conjugationEntryID = nil
            if section == .conjugation { loadConjugation() }
        }
        .onChange(of: model.dictionaryMode) { _, mode in
            section = searchSection(for: mode)
        }
        .onChange(of: section) { oldSection, newSection in
            if oldSection == .advanced, newSection != .advanced { advanced.clearSearch() }
            if newSection == .history { loadProfile() }
            else { advanced.invalidateProfile() }
        }
        .onAppear { if section == .history { loadProfile() } }
        .onDisappear { advanced.clearSearch(); advanced.invalidateProfile() }
    }

    private var dictionaryRail: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Dictionnaires").font(.system(size: 17, weight: .semibold))
                .foregroundStyle(.white).padding(.horizontal, 12).frame(height: 44)
            ScrollView {
                VStack(spacing: 1) {
                    ForEach(LexicalSection.allCases) { item in
                        if item == .matches {
                            Divider().overlay(.white.opacity(0.25)).padding(.vertical, 5)
                        }
                        LexicalRailRow(title: item.rawValue, count: count(for: item),
                                       preview: preview(for: item), selected: section == item) {
                            selectSection(item)
                        }
                    }
                }.padding(.horizontal, 6).padding(.bottom, 10)
            }
        }
        .frame(maxHeight: .infinity)
        .background(LexicalStyle.blueSidebar)
    }

    private var searchBar: some View {
        HStack(spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Un mot, une expression…", text: $model.query)
                    .textFieldStyle(.plain).focused($searchFocused)
                    .onSubmit(submitSearch)
                    .onMoveCommand { direction in
                        if direction == .down { showsSuggestions = true }
                    }
                    .accessibilityLabel("Rechercher dans les dictionnaires")
                if !model.query.isEmpty {
                    Button { model.query = ""; searchFocused = true } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                    }.help("Effacer la recherche")
                }
                Button { showsSuggestions.toggle() } label: {
                    Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
                }
                .help("Afficher les suggestions et les résultats")
                .accessibilityLabel("Afficher les suggestions et les résultats")
            }
            .font(.system(size: 12)).buttonStyle(.plain)
            .padding(.horizontal, 8).frame(height: 27)
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 5))
            .frame(minWidth: 140, idealWidth: 260, maxWidth: 380)
            .popover(isPresented: $showsSuggestions, arrowEdge: .bottom) { suggestions }
            modePicker.frame(width: 122)
            Button(action: submitSearch) { Image(systemName: "arrow.right") }
                .buttonStyle(.plain).help("Rechercher avec le mode sélectionné")
                .accessibilityLabel("Rechercher avec le mode sélectionné")
            Spacer(minLength: 0)
            favoritesMenu
        }
        .padding(.horizontal, 12).frame(height: 42)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private var modePicker: some View {
        Picker("Mode de recherche", selection: $model.dictionaryMode) {
            Text("Mot exact").tag("exact")
            Text("Commence par").tag("prefix")
            Text("Contient").tag("contains")
            Text("Finit par").tag("suffix")
            Text("Motif (*, ?)").tag("pattern")
            Text("Rimes").tag("rhyme")
            Text("Anagrammes").tag("anagram")
            Text("Anagrammes à jokers").tag("anagram_wildcard")
        }.labelsHidden().pickerStyle(.menu).controlSize(.small)
            .help(searchModeHelp ?? "Choisir le critère de recherche")
    }

    private var favoritesMenu: some View {
        Menu {
            Section("Favoris") {
                if model.favoriteWords.isEmpty { Text("Aucun favori") }
                ForEach(model.favoriteWords, id: \.self) { word in
                    Button(word) { openWord(word) }
                }
            }
            Section("Recherches récentes") {
                if model.recentWords.isEmpty { Text("Aucune recherche récente") }
                ForEach(Array(model.recentWords.prefix(15)), id: \.self) { word in
                    Button(word) { openWord(word) }
                }
            }
        } label: { Image(systemName: "star") }
        .menuStyle(.borderlessButton).fixedSize()
        .help("Favoris et recherches récentes")
        .accessibilityLabel("Favoris et recherches récentes")
    }

    private var suggestions: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Suggestions").font(.system(size: 12, weight: .semibold))
                Spacer()
                modePicker.frame(width: 140)
            }.padding(12)
            Divider()
            if let help = searchModeHelp {
                Text(help).font(.system(size: 11)).foregroundStyle(.secondary).padding(12)
            }
            if model.searchBusy {
                ProgressView("Recherche…").controlSize(.small).padding(18)
            } else if model.searchWords.isEmpty {
                Text(searchEmptyMessage).font(.system(size: 12)).foregroundStyle(.secondary)
                    .padding(18)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(model.searchWords, id: \.self) { word in
                            Button { openWord(word) } label: {
                                HStack {
                                    Text(word).font(.system(size: 14))
                                    Spacer()
                                    Image(systemName: "arrow.up.left").font(.system(size: 10))
                                        .foregroundStyle(.secondary)
                                }.padding(.horizontal, 14).padding(.vertical, 8)
                                    .contentShape(Rectangle())
                            }.buttonStyle(.plain)
                        }
                    }
                }.frame(maxHeight: 300)
            }
            Divider()
            Button("Afficher les résultats dans l’article") {
                section = searchSection(for: model.dictionaryMode)
                showsSuggestions = false
            }.buttonStyle(.link).font(.system(size: 11)).padding(12)
        }
        .frame(width: 360).fixedSize(horizontal: false, vertical: true)
    }

    private var entryTabs: some View {
        let counts = model.entries.reduce(into: [EntryLabelKey: Int]()) { $0[EntryLabelKey($1), default: 0] += 1 }
        let selectedID = selectedEntry?.id
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 18) {
                ForEach(Array(model.entries.enumerated()), id: \.element.id) { index, entry in
                    Button { selectedEntryID = entry.id } label: {
                        Text(entryLabel(entry, index: index, duplicateCount: counts[EntryLabelKey(entry)] ?? 0))
                            .font(.system(size: 11, weight: selectedID == entry.id ? .semibold : .regular))
                            .foregroundStyle(selectedID == entry.id ? SillageTheme.accent : Color.primary)
                            .padding(.vertical, 9)
                            .overlay(alignment: .bottom) {
                                if selectedID == entry.id {
                                    Rectangle().fill(SillageTheme.accent).frame(height: 2)
                                }
                            }
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selectedID == entry.id ? .isSelected : [])
                }
            }.padding(.horizontal, 18)
        }.background(LexicalStyle.paper)
    }

    private var article: some View {
        VStack(alignment: .leading, spacing: 0) {
            if section == .advanced {
                AdvancedSearchView(engine: model.engine, controller: advanced,
                                   initialQuery: model.query, openWord: openWord)
            } else if section.isSearch {
                searchResults
            } else if model.lookupBusy {
                VStack(spacing: 12) {
                    ProgressView()
                    Text("Recherche dans le corpus local…").font(.system(size: 13)).foregroundStyle(.secondary)
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if model.lookupWord.isEmpty {
                welcome
            } else {
                articleHeader
                Divider().padding(.horizontal, 20)
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 22) {
                        if section == .history {
                            LexicalHistoryView(controller: advanced, selectionKey: lexicalRequestKey) {
                                advanced.invalidateProfile()
                                loadProfile()
                            }
                        }
                        else if section.isLexicalDetails { lexicalDetailsBody }
                        else if section == .conjugation { conjugations }
                        else if let entry = selectedEntry { entryBody(entry) }
                        else { emptyField("Ce mot n’a pas d’article dans le corpus installé. Essayez une autre graphie ou sa forme de base.") }
                        if !section.isLexicalDetails, section != .history, let entry = selectedEntry { sourceNote(entry) }
                    }
                    .padding(20).frame(maxWidth: 760, alignment: .leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }.id((selectedEntry?.id ?? model.lookupWord) + ":" + section.rawValue)
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(LexicalStyle.paper)
    }

    private var welcome: some View {
        VStack(alignment: .leading, spacing: 15) {
            Text("Rechercher un mot").font(.system(size: 23, design: .serif))
            Text("Définitions, synonymes, conjugaisons et étymologies du corpus local.")
                .font(LexicalStyle.articleFont).foregroundStyle(.secondary).lineSpacing(5)
            HStack(spacing: 16) {
                ForEach(["sillage", "écrire", "nuance"], id: \.self) { word in
                    Button(word) { openWord(word) }.buttonStyle(.link)
                }
            }.font(.system(size: 13))
        }.padding(24).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var articleHeader: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            (Text(section.articleHeading + " ") + Text(selectedEntry?.word ?? model.lookupWord).bold().italic())
                .font(.system(size: 22)).textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Button { model.speakWord(selectedEntry?.word ?? model.lookupWord) } label: {
                Image(systemName: "speaker.wave.2")
            }.help("Prononcer avec la voix locale de macOS")
                .accessibilityLabel("Prononcer le mot")
            Button { model.toggleFavorite(model.lookupWord) } label: {
                Image(systemName: model.favoriteWords.contains(model.lookupWord) ? "star.fill" : "star")
                    .foregroundStyle(model.favoriteWords.contains(model.lookupWord) ? SillageTheme.accent : Color.secondary)
            }.help("Ajouter ou retirer des favoris").accessibilityLabel("Ajouter ou retirer des favoris")
        }
        .buttonStyle(.plain).padding(.horizontal, 20).padding(.vertical, 16)
    }

    @ViewBuilder private func entryBody(_ entry: LexicalEntry) -> some View {
        LazyVStack(alignment: .leading, spacing: 16) {
            if !entry.partOfSpeech.isEmpty || nonempty(entry.gender) != nil {
                Text([nonempty(entry.partOfSpeech), nonempty(entry.gender)].compactMap { $0 }.joined(separator: ", "))
                    .font(.system(size: 12)).foregroundStyle(.secondary)
            }
            switch section {
            case .definitions:
                if entry.definitions.isEmpty { emptyField("Aucune définition extraite pour cette entrée.") }
                ForEach(Array(entry.definitions.enumerated()), id: \.offset) { _, definition in
                    HStack(alignment: .top, spacing: 10) {
                        Rectangle().fill(SillageTheme.suggestion).frame(width: 5, height: 5)
                            .rotationEffect(.degrees(45)).padding(.top, 9)
                        Text(definition).font(LexicalStyle.articleFont).lineSpacing(5)
                            .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                if let example = entry.examples.first {
                    VStack(alignment: .leading, spacing: 7) {
                        Text("Exemple").font(.system(size: 11)).foregroundStyle(.secondary)
                        Text(example).font(LexicalStyle.articleFont).italic().lineSpacing(5).textSelection(.enabled)
                    }.padding(.leading, 15).padding(.top, 4)
                }
            case .synonyms: wordLinks(entry.synonyms, empty: "Aucun synonyme renseigné pour cette entrée.")
            case .antonyms: wordLinks(entry.antonyms, empty: "Aucun antonyme renseigné pour cette entrée.")
            case .related: wordLinks(entry.related, empty: "Aucune relation lexicale renseignée pour cette entrée.")
            case .etymology:
                if let etymology = nonempty(entry.etymology) {
                    Text(etymology).font(LexicalStyle.articleFont).lineSpacing(6).textSelection(.enabled)
                } else { emptyField("L’origine de ce mot n’est pas renseignée dans le corpus.") }
            case .examples:
                if entry.examples.isEmpty { emptyField("Aucun exemple disponible pour cette entrée.") }
                ForEach(Array(entry.examples.enumerated()), id: \.offset) { _, example in
                    Text(example).font(LexicalStyle.articleFont).lineSpacing(6).textSelection(.enabled)
                }
            case .forms:
                if entry.forms.isEmpty { emptyField("Aucune forme fléchie renseignée pour cette entrée.") }
                ForEach(Array(entry.forms.enumerated()), id: \.offset) { _, form in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(form.form).font(LexicalStyle.articleFont)
                        if !form.tags.isEmpty {
                            Text(form.tags.joined(separator: ", ")).font(.system(size: 11)).foregroundStyle(.secondary)
                        }
                    }.textSelection(.enabled)
                }
            default: EmptyView()
            }
        }
    }

    private var precisions: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Text("Précisions").font(.system(size: 20)).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.bottom, 8).overlay(alignment: .bottom) { Divider() }
                if section == .advanced {
                    precisionSection("Critères combinés") {
                        Text("Tous les critères doivent être satisfaits par une même notice. Les filtres restent visibles jusqu’à leur réinitialisation.")
                    }
                    precisionSection("Données publiées") {
                        Text("Phonèmes, lemmes, syllabes et fréquences proviennent de Lexique 3.83. Les définitions et registres proviennent du Wiktionnaire.")
                    }
                    precisionSection("Fréquences") {
                        Text("Les livres et les sous-titres ont chacun leur mesure par million d’occurrences. Une donnée absente ne vaut pas zéro.")
                    }
                } else if section.isSearch {
                    emptyField("Ouvrez un résultat pour consulter ses précisions.")
                } else if model.lookupBusy {
                    ProgressView().controlSize(.small)
                } else if let entry = selectedEntry {
                    precisionSection("Étymologie") {
                        Text(nonempty(entry.etymology) ?? "Étymologie non renseignée dans le corpus.")
                            .textSelection(.enabled)
                    }
                    precisionSection("Prononciation") {
                        Text(nonempty(entry.pronunciation) ?? "Prononciation non renseignée.")
                            .textSelection(.enabled)
                    }
                    precisionSection("Formes") {
                        if entry.forms.isEmpty { Text("Aucune forme fléchie renseignée.") }
                        ForEach(Array(entry.forms.prefix(8).enumerated()), id: \.offset) { _, form in
                            VStack(alignment: .leading, spacing: 3) {
                                Text(form.form).foregroundStyle(.primary)
                                if !form.tags.isEmpty {
                                    Text(form.tags.joined(separator: ", "))
                                        .font(.system(size: 10)).foregroundStyle(.secondary)
                                }
                            }.textSelection(.enabled)
                        }
                        if entry.forms.count > 8 {
                            Button("Toutes les formes (\(entry.forms.count))") { selectSection(.forms) }
                                .buttonStyle(.link)
                        }
                    }
                    precisionSection("Renvois") {
                        if entry.related.isEmpty { Text("Aucun renvoi renseigné.") }
                        ForEach(Array(entry.related.prefix(8)), id: \.self) { word in
                            Button(word) { openWord(word) }.buttonStyle(.link)
                        }
                        if entry.related.count > 8 {
                            Button("Tous les mots liés (\(entry.related.count))") { selectSection(.related) }
                                .buttonStyle(.link)
                        }
                    }
                } else {
                    emptyField(model.lookupWord.isEmpty ? "Les précisions du mot consulté apparaîtront ici." : "Aucune précision disponible pour ce mot dans le corpus.")
                }
            }.padding(16).frame(maxWidth: .infinity, alignment: .leading)
        }.id(selectedEntry?.id).frame(maxHeight: .infinity).background(LexicalStyle.paper)
    }

    private func precisionSection<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            Text(title).font(.system(size: 12, weight: .semibold)).foregroundStyle(.primary)
            content().font(.system(size: 12)).lineSpacing(3).foregroundStyle(.secondary)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private var searchResults: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(searchTitle).font(.system(size: 22)).padding(20)
            if let help = searchModeHelp {
                Text(help).font(.system(size: 11)).foregroundStyle(.secondary).padding(.horizontal, 20).padding(.bottom, 12)
            }
            Divider().padding(.horizontal, 20)
            if model.searchBusy {
                ProgressView("Recherche dans le corpus local…").controlSize(.small).padding(20)
                Spacer()
            } else if model.searchWords.isEmpty {
                emptyField(searchEmptyMessage).padding(20)
                Spacer()
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        Text("\(model.searchWords.count) résultats affichés")
                            .font(.system(size: 11)).foregroundStyle(.secondary).padding(.bottom, 12)
                        ForEach(model.searchWords, id: \.self) { word in
                            Button { openWord(word) } label: {
                                HStack {
                                    Text(word).font(LexicalStyle.articleFont)
                                    Spacer()
                                    Image(systemName: "chevron.right").font(.system(size: 10)).foregroundStyle(.secondary)
                                }.padding(.vertical, 9).contentShape(Rectangle())
                            }.buttonStyle(.plain)
                            Divider()
                        }
                        if model.dictionaryMode == "rhyme" {
                            Text("Rimes calculées à partir des prononciations renseignées dans le corpus.")
                                .font(.system(size: 11)).foregroundStyle(.secondary).padding(.top, 16)
                        }
                    }.padding(20)
                }.id(model.dictionaryMode + ":" + model.query)
            }
        }
    }

    private var searchTitle: String {
        let title: String
        switch model.dictionaryMode {
        case "exact": title = "Mot exact"
        case "suffix": title = "Mots finissant par"
        case "pattern": title = "Mots correspondant à"
        case "anagram_wildcard": title = "Anagrammes à jokers de"
        case "contains": title = "Mots contenant"
        case "rhyme": title = "Rimes avec"
        case "anagram": title = "Anagrammes de"
        default: title = "Mots commençant par"
        }
        let query = model.query.trimmingCharacters(in: .whitespacesAndNewlines)
        return query.isEmpty ? "Rechercher dans le dictionnaire" : title + " « \(query) »"
    }

    private var searchModeHelp: String? {
        switch model.dictionaryMode {
        case "pattern": return "Motif : * remplace zéro ou plusieurs lettres ; ? remplace une lettre. Aucun autre opérateur."
        case "anagram_wildcard": return "Anagrammes : chaque ? remplace une lettre de a à z, avec deux jokers au maximum. Les accents sont neutralisés ; œ compte pour oe."
        default: return nil
        }
    }

    private var searchEmptyMessage: String {
        if model.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return "Saisissez un mot ou une expression dans le champ de recherche."
        }
        if model.dictionaryMode == "rhyme" {
            return "Aucune rime disponible pour cette recherche dans les prononciations du corpus."
        }
        return "Aucun résultat pour cette recherche dans le corpus installé."
    }

    private func loadLexicalDetails(retry: Bool = false) {
        model.loadLexicalDetails(word: selectedEntry?.word ?? model.lookupWord,
                                 entryID: selectedEntry?.id, retry: retry)
    }

    @ViewBuilder private var lexicalDetailsBody: some View {
        if let details = currentLexicalDetails {
            LazyVStack(alignment: .leading, spacing: 18) {
                if let message = nonempty(details.message) { emptyField(message) }
                switch section {
                case .cooccurrences:
                    if details.cooccurrences.isEmpty { emptyField("Aucune cooccurrence extraite dans ce périmètre.") }
                    ForEach(Array(details.cooccurrences.enumerated()), id: \.offset) { _, item in
                        VStack(alignment: .leading, spacing: 7) {
                            HStack(alignment: .firstTextBaseline) {
                                Button(item.word) { openWord(item.word) }.buttonStyle(.link).font(LexicalStyle.articleFont)
                                Text("\(item.count) exemples associés dans ce périmètre")
                                    .font(.system(size: 11)).foregroundStyle(.secondary)
                            }
                            ForEach(Array(item.examples.enumerated()), id: \.offset) { _, example in
                                Text(example).font(LexicalStyle.articleFont).lineSpacing(4).textSelection(.enabled)
                            }
                        }
                    }
                case .citations:
                    if details.citations.isEmpty { emptyField("Aucune citation référencée extraite dans ce périmètre.") }
                    ForEach(Array(details.citations.enumerated()), id: \.offset) { _, citation in
                        VStack(alignment: .leading, spacing: 7) {
                            Text(citation.text).font(LexicalStyle.articleFont).italic().lineSpacing(5).textSelection(.enabled)
                            if let source = citation.sourceURL, let url = URL(string: source),
                               ["https", "http"].contains(url.scheme?.lowercased() ?? "") {
                                Link(nonempty(citation.reference) ?? "Référence source", destination: url)
                                    .font(.system(size: 12))
                            } else {
                                Text(nonempty(citation.reference) ?? "Référence non renseignée.")
                                    .font(.system(size: 12)).foregroundStyle(.secondary).textSelection(.enabled)
                            }
                            Text("Article : " + citation.entryWord).font(.system(size: 10)).foregroundStyle(.secondary)
                        }
                    }
                case .family:
                    if details.families.isEmpty { emptyField("Aucune relation de famille explicitement renseignée dans ce périmètre.") }
                    ForEach(Array(details.families.enumerated()), id: \.offset) { _, item in
                        HStack(alignment: .firstTextBaseline, spacing: 12) {
                            Button(item.word) { openWord(item.word) }.buttonStyle(.link).font(LexicalStyle.articleFont)
                            Text(nonempty(item.relation) ?? "Relation non renseignée")
                                .font(.system(size: 12)).foregroundStyle(.secondary).textSelection(.enabled)
                        }
                    }
                default: EmptyView()
                }
                Divider()
                DisclosureGroup("Périmètre et méthode") {
                    Text(nonempty(details.scope) ?? "Périmètre non renseigné.")
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                        .textSelection(.enabled).padding(.top, 6)
                }.font(.system(size: 12))
                Text(nonempty(details.source) ?? "Source non renseignée.")
                    .font(.system(size: 10)).foregroundStyle(.secondary).textSelection(.enabled)
                Text(nonempty(details.license) ?? "Licence non renseignée.")
                    .font(.system(size: 10)).foregroundStyle(.secondary).textSelection(.enabled)
            }
        } else if model.lexicalDetailsBusy {
            ProgressView("Chargement des données lexicales…").controlSize(.small)
        } else {
            emptyField(model.lexicalDetailsError ?? "Les données lexicales n’ont pas pu être chargées.")
            Button("Réessayer") { loadLexicalDetails(retry: true) }.buttonStyle(.link)
        }
    }

    private func sourceNote(_ entry: LexicalEntry) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Divider().padding(.bottom, 6)
            Text(nonempty(entry.source) ?? "Source non renseignée.")
            Text(nonempty(entry.license) ?? "Licence non renseignée.")
            if let source = entry.sourceURL, let url = URL(string: source),
               ["https", "http"].contains(url.scheme?.lowercased() ?? "") {
                Link("Article source et historique", destination: url)
            }
        }.font(.system(size: 10)).foregroundStyle(.secondary).textSelection(.enabled)
    }

    private func wordLinks(_ words: [String], empty: String) -> some View {
        Group {
            if words.isEmpty { emptyField(empty) }
            else {
                FlowLayout(spacing: 12) {
                    ForEach(words, id: \.self) { word in
                        Button(word) { openWord(word) }.buttonStyle(.link).font(LexicalStyle.articleFont)
                    }
                }
            }
        }
    }

    private func emptyField(_ message: String) -> some View {
        Text(message).font(.system(size: 13)).foregroundStyle(.secondary)
            .lineSpacing(5).frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private var conjugations: some View {
        if model.conjugationBusy {
            ProgressView("Chargement des conjugaisons…").controlSize(.small)
        } else if conjugationEntryID == (selectedEntry?.id ?? model.lookupWord), let result = model.conjugation {
            if result.tables.isEmpty { emptyField("Ce verbe n’est pas présent dans le conjugueur.") }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 230), alignment: .topLeading)],
                      alignment: .leading, spacing: 28) {
                ForEach(Array(result.tables.enumerated()), id: \.offset) { _, table in
                    VStack(alignment: .leading, spacing: 10) {
                        Text(table.mood).font(.system(size: 11)).foregroundStyle(.secondary)
                        Text(table.tense).font(.system(size: 19, design: .serif))
                        Divider()
                        ForEach(Array(table.forms.enumerated()), id: \.offset) { _, form in
                            HStack(alignment: .firstTextBaseline, spacing: 12) {
                                Text(form.pronoun).foregroundStyle(.secondary)
                                Text(form.form)
                            }.font(LexicalStyle.articleFont).textSelection(.enabled)
                        }
                    }.frame(maxWidth: .infinity, alignment: .topLeading)
                }
            }
            if !result.source.isEmpty { Text(result.source).font(.system(size: 10)).foregroundStyle(.secondary) }
        } else {
            VStack(alignment: .leading, spacing: 10) {
                emptyField("La conjugaison n’a pas pu être chargée.")
                Button("Réessayer", action: loadConjugation).buttonStyle(.link)
            }
        }
    }

    private func selectSection(_ item: LexicalSection) {
        section = item
        showsSuggestions = false
        switch item {
        case .history:
            loadProfile()
        case .conjugation:
            loadConjugation()
        case .rhymes, .anagrams:
            let mode = item == .rhymes ? "rhyme" : (model.dictionaryMode == "anagram_wildcard" ? "anagram_wildcard" : "anagram")
            if model.dictionaryMode == mode { model.scheduleSearch() }
            else { model.dictionaryMode = mode }
        case .matches:
            if !["rhyme", "anagram", "anagram_wildcard"].contains(model.dictionaryMode) { model.scheduleSearch() }
            else { model.dictionaryMode = "prefix" }
        default: break
        }
    }

    private func submitSearch() {
        showsSuggestions = false
        searchFocused = false
        if model.dictionaryMode != "prefix" { section = searchSection(for: model.dictionaryMode) }
        model.submitDictionarySearch()
    }

    private func loadConjugation() {
        guard !model.lookupWord.isEmpty else { return }
        conjugationEntryID = selectedEntry?.id ?? model.lookupWord
        model.conjugate(selectedEntry?.word ?? model.lookupWord)
    }

    private func loadProfile() {
        guard !model.lookupBusy else { return }
        advanced.loadProfile(engine: model.engine, word: selectedEntry?.word ?? model.lookupWord,
                             entryID: selectedEntry?.id, key: lexicalRequestKey)
    }

    private func openWord(_ word: String) {
        showsSuggestions = false
        searchFocused = false
        model.query = word
        model.lookup(word)
    }

    private func searchSection(for mode: String) -> LexicalSection {
        switch mode {
        case "rhyme": return .rhymes
        case "anagram", "anagram_wildcard": return .anagrams
        default: return .matches
        }
    }

    private func entryLabel(_ entry: LexicalEntry, index: Int, duplicateCount: Int) -> String {
        let details = [nonempty(entry.partOfSpeech), nonempty(entry.gender)].compactMap { $0 }
        let base = ([entry.word] + details).joined(separator: ", ")
        return duplicateCount > 1 ? base + " (\(index + 1))" : base
    }

    private func count(for item: LexicalSection) -> Int? {
        if item == .advanced { return advanced.search?.words.count }
        if item == .history {
            guard advanced.profileKey == lexicalRequestKey else { return nil }
            return advanced.profile.map { $0.history.count + $0.frequencies.count }
        }
        if item.isSearch {
            let mode = item == .rhymes ? "rhyme" : item == .anagrams ? (model.dictionaryMode == "anagram_wildcard" ? "anagram_wildcard" : "anagram") : model.dictionaryMode
            guard mode == model.dictionaryMode, item != .matches || !["rhyme", "anagram", "anagram_wildcard"].contains(mode), !model.searchBusy else { return nil }
            return model.searchWords.count
        }
        if item == .conjugation {
            guard conjugationEntryID == (selectedEntry?.id ?? model.lookupWord), !model.conjugationBusy else { return nil }
            return model.conjugation?.tables.count
        }
        if item.isLexicalDetails {
            guard let details = currentLexicalDetails else { return nil }
            switch item {
            case .cooccurrences: return details.cooccurrences.count
            case .citations: return details.citations.count
            case .family: return details.families.count
            default: return nil
            }
        }
        guard let entry = selectedEntry else { return nil }
        switch item {
        case .definitions: return entry.definitions.count
        case .synonyms: return entry.synonyms.count
        case .antonyms: return entry.antonyms.count
        case .related: return entry.related.count
        case .etymology: return nonempty(entry.etymology) == nil ? 0 : 1
        case .examples: return entry.examples.count
        case .forms: return entry.forms.count
        default: return nil
        }
    }

    private func preview(for item: LexicalSection) -> String {
        if item == .advanced { return "Définitions, phonèmes, critères combinés" }
        if item == .history { return "Preuves datées et corpus publiés" }
        if item.isSearch {
            let mode = item == .rhymes ? "rhyme" : item == .anagrams ? (model.dictionaryMode == "anagram_wildcard" ? "anagram_wildcard" : "anagram") : model.dictionaryMode
            if mode != model.dictionaryMode || (item == .matches && ["rhyme", "anagram", "anagram_wildcard"].contains(mode)) {
                return item == .rhymes ? "Rechercher à partir des sons" : item == .anagrams ? "Rechercher à partir des lettres" : "Commence par, contient"
            }
            if model.searchBusy { return "Recherche en cours…" }
            return model.searchWords.isEmpty ? "Aucun résultat affiché" : model.searchWords.prefix(5).joined(separator: ", ")
        }
        if item == .conjugation {
            guard conjugationEntryID == (selectedEntry?.id ?? model.lookupWord) else { return "Consulter le conjugueur local" }
            if model.conjugationBusy { return "Chargement…" }
            guard let result = model.conjugation else { return "Consulter le conjugueur local" }
            return result.tables.isEmpty ? "Aucune conjugaison disponible" : result.tables.prefix(3).map(\.tense).joined(separator: ", ")
        }
        if item.isLexicalDetails {
            guard let details = currentLexicalDetails else {
                return model.lexicalDetailsBusy || model.lookupBusy ? "Chargement…" : "Données indisponibles"
            }
            switch item {
            case .cooccurrences: return details.cooccurrences.isEmpty ? "Aucune cooccurrence extraite" : details.cooccurrences.prefix(5).map(\.word).joined(separator: ", ")
            case .citations: return details.citations.first?.reference ?? "Aucune citation extraite"
            case .family: return details.families.isEmpty ? "Aucune relation extraite" : details.families.prefix(5).map(\.word).joined(separator: ", ")
            default: return ""
            }
        }
        guard let entry = selectedEntry else { return model.lookupBusy ? "Chargement…" : "Aucune entrée sélectionnée" }
        switch item {
        case .definitions: return entry.definitions.first ?? "Aucune définition renseignée"
        case .synonyms: return entry.synonyms.isEmpty ? "Aucun synonyme renseigné" : entry.synonyms.prefix(6).joined(separator: ", ")
        case .antonyms: return entry.antonyms.isEmpty ? "Aucun antonyme renseigné" : entry.antonyms.prefix(6).joined(separator: ", ")
        case .related: return entry.related.isEmpty ? "Aucun mot lié renseigné" : entry.related.prefix(6).joined(separator: ", ")
        case .etymology: return nonempty(entry.etymology) ?? "Origine non renseignée"
        case .examples: return entry.examples.first ?? "Aucun exemple renseigné"
        case .forms: return entry.forms.isEmpty ? "Aucune forme renseignée" : entry.forms.prefix(5).map(\.form).joined(separator: ", ")
        default: return ""
        }
    }

    private func nonempty(_ value: String?) -> String? {
        guard let value, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return value
    }
}

@MainActor
struct GuidesView: View {
    @ObservedObject var model: WorkspaceModel
    @State private var selectedCategory: String?

    private var visibleArticles: [GuideArticle] {
        model.articles.filter { selectedCategory == nil || $0.category == selectedCategory }
    }

    /// Categories currently offered by the guide list, in display order.
    private var guideCategories: [String] {
        Dictionary(grouping: model.articles, by: \.category).keys
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }
    private var guideSelection: Binding<String?> {
        Binding(
            get: { model.selectedGuide?.id },
            set: { id in
                // The article remains open when the native list is deselected.
                // Keep its row selected rather than falling back to another guide.
                model.selectedGuideID = id ?? model.selectedGuide?.id
            }
        )
    }

    var body: some View {
        HSplitView {
            guideRail.frame(minWidth: 150, idealWidth: 160, maxWidth: 180)
            VStack(spacing: 0) {
                guideSearchBar
                Divider()
                HSplitView {
                    articleList.frame(minWidth: 190, idealWidth: 220, maxWidth: 270)
                    guideArticle.frame(minWidth: 320, maxWidth: .infinity, maxHeight: .infinity)
                }
            }.frame(minWidth: 511, maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(LexicalStyle.paper)
        .onChange(of: model.guideQuery) { _, _ in selectedCategory = nil }
        .onChange(of: model.selectedGuideID) { _, _ in reconcileCategory() }
        .onChange(of: model.articles) { _, _ in reconcileCategory() }
    }

    private var guideRail: some View {
        let byCategory = Dictionary(grouping: model.articles, by: \.category)
        let categories = guideCategories
        return VStack(alignment: .leading, spacing: 0) {
            Text("Guides").font(.system(size: 17, weight: .semibold))
                .foregroundStyle(.white).padding(.horizontal, 12).frame(height: 44)
            ScrollView {
                VStack(spacing: 1) {
                    LexicalRailRow(title: "Tous les guides", count: model.articles.count,
                                   preview: model.guideQuery.isEmpty ? "Les articles du corpus local" : "Résultats de la recherche",
                                   selected: selectedCategory == nil) { chooseCategory(nil) }
                    Divider().overlay(.white.opacity(0.25)).padding(.vertical, 5)
                    ForEach(categories, id: \.self) { category in
                        let articles = byCategory[category] ?? []
                        LexicalRailRow(title: category.isEmpty ? "Autres guides" : category,
                                       count: articles.count,
                                       preview: articles.prefix(2).map(\.title).joined(separator: ", "),
                                       selected: selectedCategory == category) { chooseCategory(category) }
                    }
                }.padding(.horizontal, 6).padding(.bottom, 10)
            }
        }.frame(maxHeight: .infinity).background(LexicalStyle.blueSidebar)
    }

    private var guideSearchBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("Rechercher dans les guides", text: $model.guideQuery)
                .textFieldStyle(.plain).onSubmit { model.searchGuides() }
                .accessibilityLabel("Rechercher dans les guides")
            if !model.guideQuery.isEmpty {
                Button { model.guideQuery = "" } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                }.buttonStyle(.plain).help("Effacer la recherche")
            }
            Spacer(minLength: 0)
            Text("\(model.articles.count) articles").font(.system(size: 11)).foregroundStyle(.secondary)
        }.font(.system(size: 12)).padding(.horizontal, 14).frame(height: 42)
            .background(Color(nsColor: .windowBackgroundColor))
    }

    private var articleList: some View {
        let articles = visibleArticles
        return VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text(selectedCategory ?? "Tous les guides").font(.system(size: 12, weight: .semibold))
                Text("\(articles.count) articles\(model.guideQuery.isEmpty ? "" : " trouvés")")
                    .font(.system(size: 10)).foregroundStyle(.secondary)
            }.padding(12)
            Divider()
            if articles.isEmpty {
                Text("Aucun article pour cette recherche.").font(.system(size: 12))
                    .foregroundStyle(.secondary).padding(12)
                Spacer()
            } else {
                List(selection: guideSelection) {
                    ForEach(articles) { article in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(article.title).font(.system(size: 12)).lineLimit(3)
                            if selectedCategory == nil {
                                Text(article.category).font(.system(size: 10)).foregroundStyle(.secondary)
                            }
                        }.padding(.vertical, 4).tag(article.id)
                    }
                }.listStyle(.plain).scrollContentBackground(.hidden)
            }
        }.frame(maxHeight: .infinity).background(LexicalStyle.paper)
    }

    private var guideArticle: some View {
        ScrollView {
            if let article = model.selectedGuide {
                VStack(alignment: .leading, spacing: 22) {
                    if !article.category.isEmpty {
                        Text(article.category).font(.system(size: 12)).foregroundStyle(SillageTheme.accent)
                    }
                    Text(article.title).font(.system(size: 30, design: .serif))
                        .fixedSize(horizontal: false, vertical: true)
                    if !article.summary.isEmpty {
                        Text(article.summary).font(LexicalStyle.articleFont).foregroundStyle(.secondary).lineSpacing(6)
                    }
                    Divider()
                    if article.body.isEmpty {
                        Text("Le contenu de ce guide n’est pas renseigné.")
                            .font(.system(size: 13)).foregroundStyle(.secondary)
                    } else {
                        Text(.init(article.body)).font(LexicalStyle.articleFont).lineSpacing(7)
                    }
                    if !article.examples.isEmpty {
                        Text("Exemples").font(.system(size: 21, weight: .semibold, design: .serif)).padding(.top, 6)
                        ForEach(Array(article.examples.enumerated()), id: \.offset) { _, example in
                            Text(example).font(LexicalStyle.articleFont).italic().lineSpacing(6)
                                .padding(.leading, 14)
                                .overlay(alignment: .leading) {
                                    Rectangle().fill(SillageTheme.suggestion.opacity(0.45)).frame(width: 2)
                                }
                        }
                    }
                    Divider().padding(.top, 8)
                    Text("Guide Sillage · rédaction originale").font(.system(size: 10)).foregroundStyle(.secondary)
                }
                .textSelection(.enabled).padding(26)
                .frame(maxWidth: 760, alignment: .leading).frame(maxWidth: .infinity, alignment: .leading)
            } else {
                ContentUnavailableView("Aucun guide trouvé", systemImage: "book.closed",
                                       description: Text("Essayez un autre terme de recherche."))
                    .padding(.top, 40)
            }
        }.id(model.selectedGuide?.id).background(LexicalStyle.paper)
    }

    private func chooseCategory(_ category: String?) {
        selectedCategory = category
        if !visibleArticles.contains(where: { $0.id == model.selectedGuideID }) {
            model.selectedGuideID = visibleArticles.first?.id
        }
    }

    private func reconcileCategory() {
        guard let category = selectedCategory else { return }
        guard guideCategories.contains(category) else { selectedCategory = nil; return }
        if let article = model.selectedGuide, article.category != category {
            selectedCategory = article.category
        }
    }
}
#endif
