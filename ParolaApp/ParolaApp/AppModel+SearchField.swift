import Foundation
import ParolaCore

/// A finished `key:value` word in the toolbar's search field, which draws it as a chip.
struct SearchFieldChip: Identifiable, Hashable {
    let token: LibrarySearchQuery.Token
    var id: String { token.text }
}

extension AppModel {
    /// Hits a result shows before "+N more hits" opens the rest.
    static let searchHitsShown = 3

    // MARK: - The toolbar field

    /// The field holds one string, `searchQuery`; these are its two halves as the field draws them.
    var searchFieldChips: [SearchFieldChip] {
        SearchTokenInput.split(searchQuery).chips.map(SearchFieldChip.init)
    }

    var searchFieldText: String {
        SearchTokenInput.split(searchQuery).text
    }

    /// A search that starts on a folder's, a person's or a label's page starts with that folder, person or label as a chip.
    func typeInSearchField(_ typed: String) {
        var chips = SearchTokenInput.split(searchQuery).chips
        let starting = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if starting, !typed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !isPastedLink(typed) {
            chips = searchContextTokens()
        }
        let settled = SearchTokenInput.settle(chips: chips, text: typed)
        search(from: settled.chips, text: settled.text)
    }

    func setSearchFieldChips(_ chips: [SearchFieldChip]) {
        search(from: chips.map(\.token), text: searchFieldText)
    }

    /// Sets the one token of each kind in `kinds`, or clears them when `tokens` is empty; the page's filter menus use it.
    func replaceSearchTokens(of kinds: Set<LibrarySearchQuery.Token.Kind>, with tokens: [LibrarySearchQuery.Token]) {
        let kept = SearchTokenInput.split(searchQuery).chips.filter { !kinds.contains($0.kind) }
        search(from: kept + tokens, text: searchFieldText)
    }

    private func search(from chips: [LibrarySearchQuery.Token], text: String) {
        let query = SearchTokenInput.join(chips: chips, text: text)
        guard query != searchQuery else { return }
        search(query)
    }

    private func isPastedLink(_ text: String) -> Bool {
        features.isEnabled(.youtube) && PastedLink.url(from: text) != nil
    }

    /// The folder, person or label the Library page is narrowed to, as the tokens that search inside it.
    func searchContextTokens() -> [LibrarySearchQuery.Token] {
        guard isBrowsingLibrary else { return [] }
        var tokens: [LibrarySearchQuery.Token] = []
        if let folder = folderPage { tokens.append(searchToken(for: folder)) }
        if let id = personFilter, let person = peopleController.person(id: id) { tokens.append(.init(kind: .person, value: person.name)) }
        if let label = labels.labelFilter { tokens.append(.init(kind: .label, value: label)) }
        return tokens
    }

    /// A folder token holds the name when it is unique and its path when it is not.
    func searchToken(for folder: LibraryFolder) -> LibrarySearchQuery.Token {
        let key = LibraryFolder.normalizedName(folder.name)
        let unique = libraryFolders.folders.filter { LibraryFolder.normalizedName($0.name) == key }.count == 1
        return .init(kind: .folder, value: unique ? folder.name : (libraryFolders.path(of: folder.id) ?? folder.name))
    }

    // MARK: - Leaving and entering the results

    /// Esc: clears the field and goes back to the page the query was typed on. False when there is nothing to clear.
    @discardableResult
    func escapeSearchField() -> Bool {
        guard !searchQuery.isEmpty else { return false }
        let back = searchReturnRoute
        clearSearch()
        if let back, back != .recording || recording != nil { route = back }
        return true
    }

    /// Return or the down arrow in the field: the first result takes the keyboard. False when there is none.
    @discardableResult
    func focusFirstResult() -> Bool {
        guard searchRanking?.isEmpty == false else { return false }
        searchResultsFocusRequests &+= 1
        return true
    }

    /// Return in the field: the search counts as one worth recalling, and the first result takes the keyboard.
    func submitSearchField() {
        quickSearch.noteRecent(searchQuery)
        focusFirstResult()
    }

    // MARK: - Hits

    /// The hits of rows the page is about to show, for the ones `runSearch` did not fetch with the first page.
    func fillSearchHits(for ids: [LibraryEntry.ID]) {
        let missing = ids.filter { !searchHitIDs.contains($0) && searchMatches[$0] != nil }
        let query = searchQuery.trimmingCharacters(in: .whitespaces)
        guard !missing.isEmpty, LibrarySearchQuery(query).hasText else { return }
        searchHitIDs.formUnion(missing)
        let version = searchResultsVersion
        Task { [weak self, library] in
            let found = await library.hits(for: missing, query: query, limit: Self.searchHitsShown)
            guard let self, searchResultsVersion == version else { return }
            searchHits.merge(found) { _, new in new }
        }
    }

    /// "+N more hits": swaps the three the row holds for all of them.
    func loadAllSearchHits(for id: LibraryEntry.ID) {
        let query = searchQuery.trimmingCharacters(in: .whitespaces)
        let version = searchResultsVersion
        Task { [weak self, library] in
            guard let all = await library.hits(for: [id], query: query, limit: nil)[id] else { return }
            guard let self, searchResultsVersion == version else { return }
            searchHits[id] = all
        }
    }

    /// A snippet on the results page opens its recording at that hit, the way a hit in the palette does.
    func openSearchHit(_ id: LibraryEntry.ID, hit: LibrarySearchHit, inNewWindow: Bool) {
        quickSearch.noteRecent(searchQuery)
        openFromQuickSearch(id, hit: hit, how: inNewWindow ? .newWindow : .here)
    }
}
