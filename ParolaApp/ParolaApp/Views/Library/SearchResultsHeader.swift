import SwiftUI
import ParolaCore

/// The results page's top: how many recordings and hits the query found, the chips that narrow it, and the bulk actions once rows are selected.
struct SearchResultsHeader: View {
    let recordings: Int
    let hits: Int?
    let hitsAreExact: Bool
    let words: String
    @Binding var selection: Set<LibraryEntry.ID>
    @Binding var pendingBulkDelete: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.hair) {
            HStack(spacing: DS.Spacing.regular) {
                Text(recordingsText)
                    .font(DS.Font.display)
                    .tracking(DS.Tracking.display)
                    .foregroundStyle(DS.Color.primaryText)
                    .lineLimit(1)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                LibraryBulkActions(selection: $selection, pendingBulkDelete: $pendingBulkDelete)
            }
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .lastTextBaseline, spacing: DS.Spacing.regular) {
                    hitsLine
                    HStack(spacing: DS.Spacing.small) { SearchFilterChips() }
                }
                .frame(minHeight: 22)
                VStack(alignment: .leading, spacing: DS.Spacing.small) {
                    hitsLine
                    LeadingFlow(spacing: DS.Spacing.small) { SearchFilterChips() }
                }
            }
        }
        .padding(.horizontal, DS.Spacing.large)
        .padding(.vertical, DS.Spacing.regular)
    }

    /// Asks for the same room whatever it says, and keeps its line when it says nothing, so the chips hold still while the query is typed.
    private var hitsLine: some View {
        Text(verbatim: hitsText ?? " ")
            .font(DS.Font.secondaryDigits)
            .foregroundStyle(DS.Color.secondaryText)
            .lineLimit(1)
            .frame(minWidth: 0, idealWidth: 180, maxWidth: .infinity, alignment: .leading)
            .accessibilityHidden(true, isEnabled: hitsText == nil)
    }

    private var recordingsText: String {
        guard recordings == 0 else { return String(localized: "\(recordings) recordings") }
        return words.isEmpty ? String(localized: "No recordings") : String(localized: "No recordings for “\(words)”")
    }

    private var hitsText: String? {
        guard let hits, hits > 0, recordings > 0, !words.isEmpty else { return nil }
        return hitsAreExact ? String(localized: "\(hits) hits for “\(words)”") : String(localized: "about \(hits) hits for “\(words)”")
    }
}

extension LibraryListContent {
    /// The transcript hits across every result: counted where the page asked for them, estimated from the match elsewhere.
    static func searchHitTotal(
        for ids: [LibraryEntry.ID],
        matches: [String: LibrarySearchIndex.Match],
        hits: [LibraryEntry.ID: LibrarySearchEntryHits],
        requested: Set<LibraryEntry.ID>
    ) -> (count: Int, isExact: Bool) {
        var total = 0
        var exact = true
        for id in ids {
            if requested.contains(id) {
                total += hits[id]?.total ?? 0
            } else if let match = matches[id], match.firstHit != nil {
                exact = false
                total += max(1, match.matchCount - match.titleHighlights.count)
            }
        }
        return (total, exact)
    }
}

/// Person, Folder, Label, Date and Language as menus that set or clear one token of the query, in the browse page's chip style.
private struct SearchFilterChips: View {
    @Environment(AppModel.self) private var model

    private var tokens: [LibrarySearchQuery.Token] { SearchTokenInput.split(model.searchQuery).chips }

    private static let datePresets: [(filter: LibraryDateRangeFilter, value: String?)] = [
        (.all, nil), (.today, "0d"), (.week, "7d"), (.month, "30d"), (.year, "1y"),
    ]

    /// Bare chips: the header lays them out, in one line or wrapped.
    @ViewBuilder
    var body: some View {
        let tokens = tokens
        scopeMenu(tokens)
        personMenu(tokens)
        folderMenu(tokens)
        labelMenu(tokens)
        dateMenu(tokens)
        languageMenu(tokens)
    }

    // MARK: - Menus

    private func scopeMenu(_ tokens: [LibrarySearchQuery.Token]) -> some View {
        let current = value(of: .scope, in: tokens)
        return Menu {
            Toggle("Everything", isOn: clearing(.scope, in: tokens))
            Divider()
            ForEach(Self.scopes, id: \.rawValue) { scope in
                Toggle(isOn: choosing(.scope, scope.rawValue, in: tokens)) { Text(Self.title(of: scope)) }
            }
        } label: {
            Text(LibrarySearchQuery.Scope(rawValue: current ?? "").map(Self.title) ?? String(localized: "Everything"))
        }
        .filterChip(isActive: current != nil)
        .axLeaf("Menu.SearchScope")
    }

    @ViewBuilder
    private func personMenu(_ tokens: [LibrarySearchQuery.Token]) -> some View {
        let people = model.knownPeople(in: nil)
        let current = value(of: .person, in: tokens)
        if !people.isEmpty || current != nil {
            Menu {
                Toggle("All People", isOn: clearing(.person, in: tokens))
                if !people.isEmpty {
                    Divider()
                    ForEach(people) { person in
                        Toggle(isOn: choosing(.person, person.name, in: tokens)) { Text(verbatim: person.name) }
                    }
                }
            } label: {
                Text(verbatim: current.map(LibraryFilterBar.capped) ?? String(localized: "People"))
            }
            .filterChip(isActive: current != nil)
            .axLeaf("Menu.SearchPeople")
        }
    }

    @ViewBuilder
    private func folderMenu(_ tokens: [LibrarySearchQuery.Token]) -> some View {
        let folders = model.libraryFolders.paths()
        let current = value(of: .folder, in: tokens)
        if !folders.isEmpty || current != nil {
            Menu {
                Toggle("All Folders", isOn: clearing(.folder, in: tokens))
                if !folders.isEmpty {
                    Divider()
                    ForEach(folders, id: \.folder.id) { entry in
                        let token = model.searchToken(for: entry.folder)
                        Toggle(isOn: choosing(.folder, token.value, in: tokens)) { Text(verbatim: entry.path) }
                    }
                }
            } label: {
                Text(verbatim: current.map(LibraryFilterBar.capped) ?? String(localized: "Folders"))
            }
            .filterChip(isActive: current != nil)
            .axLeaf("Menu.SearchFolders")
        }
    }

    @ViewBuilder
    private func labelMenu(_ tokens: [LibrarySearchQuery.Token]) -> some View {
        let labels = model.knownLabels(in: nil)
        let current = value(of: .label, in: tokens)
        if !labels.isEmpty || current != nil {
            Menu {
                Toggle("All Labels", isOn: clearing(.label, in: tokens))
                if !labels.isEmpty {
                    Divider()
                    ForEach(labels, id: \.self) { label in
                        Toggle(isOn: choosing(.label, label, in: tokens)) { LabelMenuTitle(label, tint: model.labels.tint(of: label)) }
                    }
                }
            } label: {
                Text(verbatim: current.map(LibraryFilterBar.capped) ?? String(localized: "Labels"))
            }
            .filterChip(isActive: current != nil)
            .axLeaf("Menu.SearchLabels")
        }
    }

    private func dateMenu(_ tokens: [LibrarySearchQuery.Token]) -> some View {
        let range = tokens.filter { $0.kind == .after || $0.kind == .before }
        let preset = Self.datePresets.first { $0.value == range.first?.value && range.count == 1 && range.first?.kind == .after }
        let active = range.isEmpty ? Self.datePresets[0].filter : preset?.filter
        return Menu {
            ForEach(Self.datePresets, id: \.filter) { option in
                Toggle(isOn: Binding(
                    get: { active == option.filter },
                    set: { if $0 { model.replaceSearchTokens(of: [.after, .before], with: option.value.map { [.init(kind: .after, value: $0)] } ?? []) } }
                )) { Text(option.filter.label) }
            }
        } label: {
            if let active {
                Text(active.label)
            } else {
                Text(verbatim: LibraryFilterBar.capped(range.map(\.text).joined(separator: " ")))
            }
        }
        .filterChip(isActive: !range.isEmpty)
        .axLeaf("Menu.SearchDate")
    }

    @ViewBuilder
    private func languageMenu(_ tokens: [LibrarySearchQuery.Token]) -> some View {
        let languages = model.knownLanguages(in: nil).map { $0.lowercased() }
        let current = value(of: .lang, in: tokens)
        if languages.count >= 2 || current != nil {
            Menu {
                Toggle("All Languages", isOn: clearing(.lang, in: tokens))
                Divider()
                ForEach(languages, id: \.self) { code in
                    Toggle(isOn: choosing(.lang, code, in: tokens)) { Text(verbatim: Self.languageName(code)) }
                }
            } label: {
                Text(verbatim: current.map(Self.languageName) ?? String(localized: "Language"))
            }
            .filterChip(isActive: current != nil)
            .axLeaf("Menu.SearchLanguage")
        }
    }

    // MARK: - Tokens

    private static let scopes: [LibrarySearchQuery.Scope] = [.titles, .transcripts]

    private static func title(of scope: LibrarySearchQuery.Scope) -> String {
        switch scope {
        case .titles: String(localized: "Titles only")
        case .transcripts: String(localized: "Transcripts only")
        }
    }

    private static func languageName(_ code: String) -> String {
        LanguageDisplay.name(for: code) ?? code.uppercased()
    }

    private func value(of kind: LibrarySearchQuery.Token.Kind, in tokens: [LibrarySearchQuery.Token]) -> String? {
        tokens.first { $0.kind == kind }?.value
    }

    private func clearing(_ kind: LibrarySearchQuery.Token.Kind, in tokens: [LibrarySearchQuery.Token]) -> Binding<Bool> {
        Binding(
            get: { !tokens.contains { $0.kind == kind } },
            set: { if $0 { model.replaceSearchTokens(of: [kind], with: []) } }
        )
    }

    /// A checkmark on the one value the query holds; choosing it again clears the token.
    private func choosing(_ kind: LibrarySearchQuery.Token.Kind, _ value: String, in tokens: [LibrarySearchQuery.Token]) -> Binding<Bool> {
        Binding(
            get: { tokens.contains { $0.kind == kind && $0.value.compare(value, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame } },
            set: { model.replaceSearchTokens(of: [kind], with: $0 ? [.init(kind: kind, value: value)] : []) }
        )
    }
}
