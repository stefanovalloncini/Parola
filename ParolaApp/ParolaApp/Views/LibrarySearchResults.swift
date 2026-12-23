import SwiftUI
import ParolaCore

/// The results of a library query, in a list of their own: a keystroke re-ranks these rows and never the browse list's.
struct LibrarySearchResults: View {
    /// Rows are realised a page at a time, so a broad prefix hands the list a few dozen rows to diff, not the library.
    static let pageSize = 50
    /// How close to the last realised row the next page is fetched, so scrolling never reaches the end first.
    static let pageLead = 15

    @Environment(AppModel.self) private var model
    let ranking: [LibraryEntry.ID]
    let focus: FocusState<LibraryListFocus?>.Binding

    @State private var selection: Set<LibraryEntry.ID> = []
    @State private var pendingBulkDelete = false
    @State private var renamingEntry: LibraryEntry?
    @State private var renameDraft: String = ""
    @State private var resultIDs: [LibraryEntry.ID] = []
    @State private var rows: [LibraryRowDisplay] = []
    @State private var items: [LibraryListItem] = []
    @State private var shownCount = LibrarySearchResults.pageSize
    @State private var shownQuery = ""
    @State private var animatesRows = false
    @State private var titleInToolbar = false

    /// True once a row within a lead's distance of the last realised one is on screen and more results wait.
    static func wantsNextPage(appearedAt index: Int, shown: Int, total: Int) -> Bool {
        total > shown && index >= shown - pageLead
    }

    private func recompute() {
        let resolved = ranking.compactMap { model.libraryEntry(id: $0) }
        var cache = model.librarySearchDisplays
        cache.prune(keeping: ranking)
        let usualLanguage = model.usualLanguage
        let displays = resolved.prefix(shownCount).map {
            cache.display(
                for: $0, excerpt: nil, usualLanguage: usualLanguage,
                showsAITitle: model.settings.showAITitles, showsAISummary: model.settings.showAISummaries
            )
        }
        model.librarySearchDisplays = cache
        resultIDs = resolved.map(\.id)
        rows = displays
        items = LibraryListItem.items(for: groups(of: displays))
        selection.formIntersection(resultIDs)
        model.fillSearchSnippets(for: displays.map(\.id))
    }

    /// When no recording holds every word, the page says these hold some of them.
    private func groups(of displays: [LibraryRowDisplay]) -> [LibraryDateGroups.Group] {
        guard !displays.isEmpty else { return [] }
        let partial = model.searchMatches[displays[0].id]?.isPartial == true
        return [LibraryDateGroups.Group(id: "results", title: partial ? String(localized: "Some of your words") : nil, rows: displays)]
    }

    /// Any row near the end counts, not one fixed row: a jump to the end can realise the last rows and skip the ones before.
    private func rowAppeared(_ id: LibraryEntry.ID) {
        guard let index = rows.firstIndex(where: { $0.id == id }),
              Self.wantsNextPage(appearedAt: index, shown: rows.count, total: resultIDs.count) else { return }
        shownCount = rows.count + Self.pageSize
        recompute()
    }

    /// The table's Select All reaches only the rows it holds. While more results wait, the next page is realised before
    /// the last row can be clicked, so a selection of every realised row is Select All (or Shift-extend to the end).
    static func reachesEveryResult(_ selection: Set<LibraryEntry.ID>, realised: [LibraryEntry.ID], total: Int) -> Bool {
        total > realised.count && realised.count > 1 && selection.count == realised.count && selection == Set(realised)
    }

    /// Bulk Export and Delete act on the selection, so it takes every hit; rows realised later come up selected.
    private var selectionBinding: Binding<Set<LibraryEntry.ID>> {
        Binding(
            get: { selection },
            set: { proposed in
                guard Self.reachesEveryResult(proposed, realised: rows.map(\.id), total: resultIDs.count) else {
                    selection = proposed
                    return
                }
                selection = Set(resultIDs)
            }
        )
    }

    var body: some View {
        Group {
            if rows.isEmpty {
                VStack(spacing: 0) {
                    pageTop
                        .readingColumnMargins()
                        .padding(.top, DS.Layout.pageHeaderTop)
                    emptyState
                }
            } else {
                ScrollViewReader { proxy in
                    LibraryRowList(
                        items: items,
                        selection: selectionBinding,
                        // Read over every result, not the realised rows, so the column doesn't jump as pages land.
                        detail: .match(
                            showsTimestamp: LibraryListContent.showsTimestampSlot(for: resultIDs, matches: model.searchMatches),
                            query: model.searchQuery
                        ),
                        animatesRows: animatesRows,
                        rename: { entry in
                            renameDraft = LibraryEntryDisplay.listTitle(for: entry, showsAITitle: model.settings.showAITitles)
                            renamingEntry = entry
                        },
                        pendingBulkDelete: $pendingBulkDelete,
                        focus: focus,
                        focusKey: .results,
                        rowAppeared: rowAppeared,
                        titleScrolledAway: $titleInToolbar,
                        top: pageTop
                            .pageHeaderInListRow()
                            .padding(.top, DS.Layout.pageHeaderTopInList)
                    )
                    .onAppear {
                        guard let id = model.libraryReveal?.entryID, rows.contains(where: { $0.id == id }) else { return }
                        model.libraryReveal = nil
                        selection = [id]
                        proxy.scrollTo(id, anchor: .center)
                        DispatchQueue.main.async { focus.wrappedValue = .results }
                    }
                    // Back to the page's top, title block and first result, before rows near the old scroll can ask for the next page.
                    .onChange(of: shownQuery) { _, _ in
                        proxy.scrollTo(LibraryListItem.pageTopID, anchor: .top)
                    }
                    .background { FailureScroll(proxy: proxy, titleScrolledAway: titleInToolbar) }
                }
            }
        }
        .toolbar {
            ToolbarItem(placement: .principal) {
                CompactPageTitle(title: compactTitle, count: resultIDs.count, isShown: $titleInToolbar, hidden: false)
            }
            .sharedBackgroundVisibility(.hidden)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear {
            shownQuery = model.searchQuery
            recompute()
        }
        .task { animatesRows = true }
        // A new query starts from the first page; the same query re-ranked after a library change keeps the pages it had.
        .onChange(of: ranking) { _, _ in
            if model.searchQuery != shownQuery {
                shownQuery = model.searchQuery
                shownCount = Self.pageSize
            }
            recompute()
        }
        .onChange(of: model.libraryVersion) { _, _ in recompute() }
        .onChange(of: model.searchResultsFocusRequests) { _, _ in
            guard let first = rows.first else { return }
            focus.wrappedValue = .results
            selection = [first.id]
        }
        .onExitCommand { model.escapeSearchField() }
        // A row's time names its day, so midnight has to rewrite it.
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in recompute() }
        .onReceive(NotificationCenter.default.publisher(for: NSLocale.currentLocaleDidChangeNotification)) { _ in
            model.librarySearchDisplays.removeAll()
            recompute()
        }
        .modifier(LibraryListAlerts(
            selection: $selection,
            pendingBulkDelete: $pendingBulkDelete,
            renamingEntry: $renamingEntry,
            renameDraft: $renameDraft,
            entryOrder: { rows.map(\.id) }
        ))
    }

    private var queryText: String {
        model.searchQuery.trimmingCharacters(in: .whitespaces)
    }

    private var compactTitle: String {
        queryText.isEmpty ? String(localized: "Search results") : String(localized: "Results for “\(queryText)”")
    }

    private var pageTop: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            LibraryFailureBanner(insets: EdgeInsets(
                top: DS.Spacing.regular, leading: DS.Spacing.large, bottom: 0, trailing: DS.Spacing.large
            ))
        }
    }

    private var header: some View {
        let total = LibraryListContent.searchHitTotal(
            for: resultIDs, matches: model.searchMatches, hits: model.searchHits, requested: model.searchHitIDs
        )
        let query = LibrarySearchQuery(model.searchQuery)
        return SearchResultsHeader(
            recordings: resultIDs.count,
            hits: query.hasText ? total.count : nil,
            hitsAreExact: total.isExact,
            words: query.freeText,
            selection: $selection,
            pendingBulkDelete: $pendingBulkDelete
        )
    }

    private var emptyState: some View {
        NoResultsView(showsTitle: false, message: "Search looks in titles and transcript text.")
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
