import AppKit
import SwiftUI
import ParolaCore

enum LibraryEmptyAction {
    case recordMicrophone
    case recordSystemAudio
    case startDictation
    case meetingSettings
    case dictationSettings

    /// What a Record action records from; nil for the others.
    var recordSource: AppModel.RecordSource? {
        switch self {
        case .recordMicrophone: .microphone
        case .recordSystemAudio: .systemAudio
        case .startDictation, .meetingSettings, .dictationSettings: nil
        }
    }
}

/// What an emptied list shows: the page's own empty state when it holds nothing, Clear Filters when the filters hid it all.
enum LibraryEmptyState {
    enum Kind {
        case none
        case emptyLibrary
        case noMatches
    }

    /// Nothing is empty before the first scan lands; `entryCount` is the page before any filter, so Clear Filters needs one on.
    static func kind(entryCount: Int, visibleCount: Int, filtersActive: Bool, loaded: Bool = true) -> Kind {
        guard loaded else { return .none }
        if entryCount == 0 { return .emptyLibrary }
        return visibleCount == 0 && filtersActive ? .noMatches : .none
    }

    /// The page's category, or the whole library: a person narrows a page like any other filter.
    static func entryCount(in entries: [LibraryEntry], category: EntryCategory?, folder: Set<UUID>? = nil) -> Int {
        guard category != nil || folder != nil else { return entries.count }
        return entries.count { entry in
            if let category, entry.category != category { return false }
            if let folder, !(entry.folderID.map(folder.contains) ?? false) { return false }
            return true
        }
    }

    /// The hero belongs to the Library page itself; a category or a person over an empty library keeps its own empty state.
    static func showsHero(_ kind: Kind, category: EntryCategory?, person: UUID?, folder: UUID? = nil) -> Bool {
        kind == .emptyLibrary && category == nil && person == nil && folder == nil
    }
}

enum LibraryListContent {
    /// A Record action waits while a take runs, as the hero's Record does.
    @MainActor
    static func isAvailable(_ action: LibraryEmptyAction, in model: AppModel) -> Bool {
        action.recordSource.map { model.canStartTake($0) } ?? true
    }

    /// Leads with the action that produces the kind of entry the category holds; Open Files is in the toolbar and the File menu.
    static func emptyActions(for category: EntryCategory, features: FeatureSet) -> [LibraryEmptyAction] {
        var actions: [LibraryEmptyAction] = []
        if category == .meeting, features.isEnabled(.meetings) { actions.append(.recordSystemAudio) }
        if category == .dictation, features.isEnabled(.dictation) { actions.append(.startDictation) }
        if category == .transcription, features.isEnabled(.micRecording) { actions.append(.recordMicrophone) }
        if category == .meeting, features.isEnabled(.meetings) { actions.append(.meetingSettings) }
        if category == .dictation, features.isEnabled(.dictation) { actions.append(.dictationSettings) }
        return actions
    }

    /// The source keys, not `LocalizedStringKey`, so the casing rule can be asserted over them.
    static func emptyTitle(for category: EntryCategory) -> String {
        switch category {
        case .transcription: return "No Transcriptions Yet"
        case .meeting: return "No Meetings Yet"
        case .dictation: return "No Dictations Yet"
        }
    }

    static func emptyMessage(for category: EntryCategory) -> LocalizedStringKey {
        switch category {
        case .transcription: "Files you transcribe and takes you record land here."
        case .meeting: "Calls you record from a meeting app or system audio land here."
        case .dictation: "Dictations you make anywhere on this Mac land here."
        }
    }

    struct PageTotals: Equatable {
        var count = 0
        var seconds: Double = 0
        var bytes: Int64 = 0
        var lastChange: Date?
    }

    /// The header counts what the filters leave on screen, so its numbers always match the rows under it.
    static func totals(of shown: [LibraryEntry], sizes: [String: Int64]) -> PageTotals {
        var totals = PageTotals()
        for entry in shown {
            totals.count += 1
            totals.seconds += entry.durationSeconds ?? 0
            totals.bytes += sizes[entry.id] ?? 0
            let changed = entry.updatedAt.map { max($0, entry.createdAt) } ?? entry.createdAt
            totals.lastChange = totals.lastChange.map { max($0, changed) } ?? changed
        }
        return totals
    }

    /// What the page holds before its filters: a category, else a person's own page, else the library.
    static func pageCount(of entries: [LibraryEntry], category: EntryCategory?, person: UUID?, folder: Set<UUID>? = nil) -> Int {
        let pagePerson = category == nil && folder == nil ? person : nil
        return entries.count { entry in
            if let category, entry.category != category { return false }
            if let folder, !(entry.folderID.map(folder.contains) ?? false) { return false }
            if let pagePerson, !entry.assigns(personID: pagePerson) { return false }
            return true
        }
    }

    /// A browse list sits under the results only when clearing the query would show it: not over a transcript, unless a failure's banner is up.
    static func showsBrowseList(hasTranscript: Bool, failed: Bool) -> Bool {
        !hasTranscript || failed
    }

    /// What Clear Filters resets: every dimension the list can be narrowed by, including the person.
    static func clearFilters(
        labelFilter: inout String?,
        languageFilter: inout String?,
        dateRangeFilter: inout LibraryDateRangeFilter,
        personFilter: inout UUID?
    ) {
        labelFilter = nil
        languageFilter = nil
        dateRangeFilter = .all
        personFilter = nil
    }

    struct ActiveFilters: Equatable {
        var label: String? = nil
        var language: String? = nil
        var dateRange: LibraryDateRangeFilter = .all
        var person: UUID? = nil

        var isEmpty: Bool { label == nil && language == nil && dateRange == .all && person == nil }
    }

    /// Filters survive a category switch, but one the new category has no row for is dropped, not carried over empty.
    static func filters(
        _ active: ActiveFilters,
        survivingIn category: EntryCategory?,
        entries: [LibraryEntry],
        folder: Set<UUID>? = nil
    ) -> ActiveFilters {
        func matchesSomething(
            label: String? = nil,
            language: String? = nil,
            dateRange: LibraryDateRangeFilter = .all,
            person: UUID? = nil
        ) -> Bool {
            anyRow(
                in: entries, category: category, labelFilter: label, languageFilter: language,
                dateRange: dateRange, personFilter: person, folder: folder
            )
        }
        var kept = active
        if kept.label != nil, !matchesSomething(label: kept.label) { kept.label = nil }
        if kept.language != nil, !matchesSomething(language: kept.language) { kept.language = nil }
        if kept.person != nil, !matchesSomething(person: kept.person) { kept.person = nil }
        if kept.dateRange != .all,
           !matchesSomething(label: kept.label, language: kept.language, dateRange: kept.dateRange, person: kept.person) {
            kept.dateRange = .all
        }
        return kept
    }

    /// The same test `rows` applies, without building the array a caller only measures for emptiness.
    private static func anyRow(
        in entries: [LibraryEntry],
        category: EntryCategory?,
        labelFilter: String?,
        languageFilter: String?,
        dateRange: LibraryDateRangeFilter,
        personFilter: UUID?,
        folder: Set<UUID>?
    ) -> Bool {
        let cutoff = dateRange.cutoff
        let labelKey = labelFilter.map(LibraryLabel.normalizedName)
        return entries.contains {
            matches(
                $0, category: category, labelKey: labelKey, languageFilter: languageFilter,
                cutoff: cutoff, personFilter: personFilter, folder: folder
            )
        }
    }

    private static func matches(
        _ entry: LibraryEntry,
        category: EntryCategory?,
        labelKey: String?,
        languageFilter: String?,
        cutoff: Date?,
        personFilter: UUID?,
        folder: Set<UUID>? = nil
    ) -> Bool {
        if let category, entry.category != category { return false }
        if let folder, !(entry.folderID.map(folder.contains) ?? false) { return false }
        if let personFilter, !entry.assigns(personID: personFilter) { return false }
        if let labelKey, !entry.labels.contains(where: { LibraryLabel.normalizedName($0) == labelKey }) { return false }
        if let languageFilter, LanguageDisplay.code(for: entry.language) != languageFilter { return false }
        if let cutoff, entry.createdAt < cutoff { return false }
        return true
    }

    static func totalsLabel(
        for count: Int,
        bundle: Bundle = .main,
        locale: Locale = AppFormat.locale
    ) -> String? {
        guard count > 0 else { return nil }
        if count == 1 { return String(localized: "1 transcript", bundle: bundle, locale: locale) }
        return String(localized: "\(count) transcripts", bundle: bundle, locale: locale)
    }

    /// The search page counts two things: the entries that matched, and the hits they hold between them.
    static func searchTotalsLabel(
        entries: Int,
        matches: Int,
        locale: Locale = AppFormat.locale
    ) -> String? {
        guard let transcripts = totalsLabel(for: entries, locale: locale) else { return nil }
        guard matches > 0 else { return transcripts }
        return "\(transcripts) · \(matchesLabel(matches, locale: locale))"
    }

    /// The rows keep a column for the time so their snippets line up; a list where nothing was spoken keeps its width.
    static func showsTimestampSlot(
        for ids: [LibraryEntry.ID],
        matches: [String: LibrarySearchIndex.Match]
    ) -> Bool {
        ids.contains { matches[$0]?.firstHit != nil }
    }

    /// Reads the counts live: a query edit can leave the same entries matching a different number of times.
    static func searchTotalsLabel(
        for ids: [LibraryEntry.ID],
        matches: [String: LibrarySearchIndex.Match],
        locale: Locale = AppFormat.locale
    ) -> String? {
        searchTotalsLabel(
            entries: ids.count,
            matches: ids.reduce(0) { $0 + (matches[$1]?.matchCount ?? 0) },
            locale: locale
        )
    }

    static func matchesLabel(_ count: Int, locale: Locale = AppFormat.locale) -> String {
        if count == 1 { return String(localized: "1 match", locale: locale) }
        return String(localized: "\(count) matches", locale: locale)
    }

    static func rows(
        from entries: [LibraryEntry],
        category: EntryCategory?,
        labelFilter: String?,
        languageFilter: String?,
        dateRange: LibraryDateRangeFilter,
        personFilter: UUID?,
        folder: Set<UUID>? = nil
    ) -> [LibraryEntry] {
        let cutoff = dateRange.cutoff
        let labelKey = labelFilter.map(LibraryLabel.normalizedName)
        let filtered = entries.filter {
            matches(
                $0, category: category, labelKey: labelKey, languageFilter: languageFilter,
                cutoff: cutoff, personFilter: personFilter, folder: folder
            )
        }
        // The entries arrive in the order the Sort menu picked; only pinning is layered on top.
        return filtered.filter(\.pinned) + filtered.filter { !$0.pinned }
    }

    struct OpenRequest: Equatable {
        let id: LibraryEntry.ID
        let inNewWindow: Bool
    }

    /// Double-click and Return open the one row they land on, in its own window with Option; several rows open nothing.
    static func openRequest(for ids: Set<LibraryEntry.ID>, modifiers: NSEvent.ModifierFlags) -> OpenRequest? {
        guard ids.count == 1, let id = ids.first else { return nil }
        return OpenRequest(id: id, inNewWindow: modifiers.contains(.option))
    }
}

/// The library's content area: the browse list, with a query's results laid over it while one is open.
struct LibraryListView: View {
    let category: EntryCategory?
    var folder: UUID?
    /// Whether clearing the query would show a browse list; a loaded transcript has none under its results.
    let browses: Bool
    let searchRanking: [LibraryEntry.ID]?
    /// The address in the search field, when it is one Parola can fetch: the link page stands in for results.
    var link: URL?

    /// Built the first time it would show, then kept up behind any results, so a query never re-diffs its rows.
    @State private var browseMounted = false
    @FocusState private var focus: LibraryListFocus?
    @Environment(AppModel.self) private var model

    private var showsHistory: Bool {
        browses && category == .dictation && model.dictationHistoryAllowed && model.dictationsPage == .history
    }

    /// While History shows, results and the link page never cover it.
    private var searching: Bool { !showsHistory && (searchRanking != nil || link != nil) }
    private var browseCovered: Bool { searching || showsHistory }

    var body: some View {
        ZStack {
            if browseMounted {
                LibraryBrowseList(category: category, folder: folder, focus: $focus, isCovered: browseCovered)
                    .equatable()
                    .opacity(browseCovered ? 0 : 1)
                    .allowsHitTesting(!browseCovered)
                    .accessibilityHidden(browseCovered)
            }
            if showsHistory {
                DictationHistoryPage()
            } else if let link {
                LinkSearchPage(link: link)
            } else if let searchRanking {
                LibrarySearchResults(ranking: searchRanking, focus: $focus)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(DS.Palette.page)
        .headerBandPage()
        .onAppear { syncBrowseMount() }
        .onChange(of: browses) { _, _ in syncBrowseMount() }
        .onChange(of: searching) { _, _ in
            syncBrowseMount()
            // The list with the keyboard hands it to the one taking its place.
            switch focus {
            case .browse? where searching: focus = resultsTakeFocus ? .results : nil
            case .results? where !searching: focus = .browse
            default: break
            }
        }
        // The covered list stays in the key view loop, so Tab can still land on it; the keyboard moves past it.
        .onChange(of: focus) { old, new in
            guard searching, new == .browse else { return }
            focus = old != .results && resultsTakeFocus ? .results : nil
        }
        .axBranch("Library")
    }

    private var resultsTakeFocus: Bool {
        !(searchRanking?.isEmpty ?? true)
    }

    private func syncBrowseMount() {
        if !browses {
            browseMounted = false
        } else if !searching {
            browseMounted = true
        }
    }
}

/// Test seam: counts a Library list's row-recompute passes, so a test can tell whether one event rebuilt it twice.
@MainActor
final class LibraryRecomputePasses {
    private(set) var count = 0

    func note() {
        count += 1
    }
}

extension EnvironmentValues {
    @Entry var libraryRecomputePasses: LibraryRecomputePasses?
}

/// A category's rows, or all of them, with the filters and the date groups.
private struct LibraryBrowseList: View, Equatable {
    @Environment(AppModel.self) private var model
    @Environment(\.libraryRecomputePasses) private var recomputePasses
    @Environment(\.showsRecentShelf) private var showsRecentShelf
    let category: EntryCategory?
    let folder: UUID?
    let focus: FocusState<LibraryListFocus?>.Binding
    /// True while results or the link page stand over this list, which then keeps its place without raising the band or the toolbar title.
    let isCovered: Bool

    /// The focus binding is left out: it never changes, and comparing it would re-run this body on every keystroke.
    nonisolated static func == (lhs: LibraryBrowseList, rhs: LibraryBrowseList) -> Bool {
        lhs.category == rhs.category && lhs.folder == rhs.folder && lhs.isCovered == rhs.isCovered
    }

    @State private var selection: Set<LibraryEntry.ID> = []
    @State private var pendingBulkDelete = false
    @State private var revealTarget: LibraryEntry.ID?
    @State private var renamingEntry: LibraryEntry?
    @State private var renameDraft: String = ""
    @State private var rowItems: [LibraryListItem] = []
    @State private var shownTotals = LibraryListContent.PageTotals()
    @State private var pageCount = 0
    /// Set with `rowItems`, from the same library and filters, so no pass judges new filters against rows not yet rebuilt.
    @State private var emptyKind = LibraryEmptyState.Kind.none
    @State private var showsHero = false
    @State private var libraryLoaded = false
    @State private var animatesRows = false
    @State private var shelfRows: [LibraryRowDisplay] = []
    @State private var shelfTiles = RecentShelfRules.maximumTiles
    @State private var titleInToolbar = false
    /// The Library page's folder shelf; empty on every other page, and while a filter narrows the list.
    @State private var shelfFolders: [LibraryFolder] = []

    /// A folder page lists its own transcripts; its subfolders show as cards above them.
    private var folderScope: Set<UUID>? {
        folder.map { [$0] }
    }

    private var activeFilters: LibraryListContent.ActiveFilters {
        LibraryListContent.ActiveFilters(
            label: model.labels.labelFilter, language: model.languageFilter, dateRange: model.dateRangeFilter, person: model.personFilter
        )
    }

    /// Filters outlive the list, so whatever page it opens on drops the ones it has no row for; the person is navigation's.
    @discardableResult
    private func keepFiltersThatMatch(in category: EntryCategory?) -> LibraryListContent.ActiveFilters {
        var kept = LibraryListContent.filters(activeFilters, survivingIn: category, entries: model.libraryEntries, folder: folderScope)
        kept.person = activeFilters.person
        if model.labels.labelFilter != kept.label { model.labels.labelFilter = kept.label }
        if model.languageFilter != kept.language { model.languageFilter = kept.language }
        if model.dateRangeFilter != kept.dateRange { model.dateRangeFilter = kept.dateRange }
        return kept
    }

    /// Narrows the category on screen; unlike a sidebar or bridge pick it never navigates.
    private var personFilterBinding: Binding<UUID?> {
        Binding(get: { model.personFilter }, set: { model.personFilter = $0 })
    }

    @discardableResult
    private func recomputeEntries() -> [LibraryEntry] {
        recomputeEntries(with: activeFilters)
    }

    /// Takes filters explicitly so a category switch can recompute with the ones it just dropped, not `@State` it just wrote.
    @discardableResult
    private func recomputeEntries(with filters: LibraryListContent.ActiveFilters) -> [LibraryEntry] {
        recomputePasses?.note()
        let scope = folderScope
        let computed = LibraryListContent.rows(
            from: model.libraryEntries,
            category: category,
            labelFilter: filters.label,
            languageFilter: filters.language,
            dateRange: filters.dateRange,
            personFilter: filters.person,
            folder: scope
        )
        let pageCount = LibraryListContent.pageCount(
            of: model.libraryEntries, category: category, person: filters.person, folder: scope
        )
        let shelved = !showsRecentShelf || model.settings.libraryLayout == .grid ? [] : RecentShelfRules.entries(
            in: computed, pageCount: pageCount, sortOrder: model.settings.librarySortOrder, filters: filters, tiles: shelfTiles
        )
        let shelvedIDs = Set(shelved.lazy.map(\.id))
        var cache = model.libraryBrowseDisplays
        cache.prune(keeping: model.libraryEntries.lazy.map(\.id))
        let headers = LibraryDateGroups.Headers(sortOrder: model.settings.librarySortOrder, groupsByDate: model.settings.libraryGroupsByDate)
        let usualLanguage = model.usualLanguage
        let tree = model.libraryFolders
        let badges = Dictionary(uniqueKeysWithValues: tree.folders.map { folder in
            (folder.id, LibraryFolderBadge(
                id: folder.id, name: folder.name, path: model.folderPathName(folder.id) ?? folder.name,
                color: folder.color, symbol: folder.symbol
            ))
        })
        let pageFolder = folder
        let badge = { (entry: LibraryEntry) -> LibraryFolderBadge? in
            tree.folderID(of: entry).flatMap { $0 == pageFolder ? nil : badges[$0] }
        }
        let displays = computed.lazy.filter { !shelvedIDs.contains($0.id) }.map { entry -> LibraryRowDisplay in
            cache.display(
                for: entry, excerpt: model.libraryExcerpts[entry.id],
                when: headers.when(for: entry), usualLanguage: usualLanguage,
                folder: badge(entry),
                showsAITitle: model.settings.showAITitles, showsAISummary: model.settings.showAISummaries
            )
        }
        model.libraryBrowseDisplays = cache
        shelfRows = shelved.map { entry in
            LibraryRowDisplay(
                entry: entry, excerpt: model.libraryExcerpts[entry.id],
                when: LibraryRowFormat.when(entry.createdAt, under: nil, edges: headers.edges, locale: headers.locale),
                usualLanguage: usualLanguage, folder: badge(entry),
                showsAITitle: model.settings.showAITitles, showsAISummary: model.settings.showAISummaries
            )
        }
        rowItems = LibraryListItem.items(for: headers.groups(for: Array(displays)))
        selection = LibrarySelectionRules.kept(selection, shown: computed.lazy.map(\.id))
        shownTotals = LibraryListContent.totals(of: computed, sizes: model.libraryBundleSizes)
        self.pageCount = pageCount
        libraryLoaded = model.libraryLoaded
        emptyKind = LibraryEmptyState.kind(
            entryCount: LibraryEmptyState.entryCount(in: model.libraryEntries, category: category, folder: scope),
            visibleCount: computed.count,
            filtersActive: !filters.isEmpty,
            loaded: libraryLoaded
        )
        showsHero = LibraryEmptyState.showsHero(emptyKind, category: category, person: filters.person, folder: folder)
        recomputeShelfFolders(filters: filters)
        applyPendingReveal(in: computed, shelved: shelvedIDs)
        return computed
    }

    /// Pinned folders, then the rest by last use, on the Library page itself; read from the summaries the model keeps, never rescanned here.
    private func recomputeShelfFolders(filters: LibraryListContent.ActiveFilters? = nil) {
        let filters = filters ?? activeFilters
        let shows = category == nil && folder == nil && filters.isEmpty && emptyKind == .none
        let shelf = shows ? model.folderShelf : []
        if shelf != shelfFolders { shelfFolders = shelf }
    }

    /// ⌥↩ in the palette: selects the entry and scrolls to it once a list that holds it is up.
    private func applyPendingReveal(in computed: [LibraryEntry], shelved: Set<LibraryEntry.ID>) {
        guard !isCovered, let request = model.libraryReveal else { return }
        guard Date().timeIntervalSince(request.requestedAt) < 3 else {
            model.libraryReveal = nil
            return
        }
        guard computed.contains(where: { $0.id == request.entryID }) else { return }
        selection = [request.entryID]
        revealTarget = shelved.contains(request.entryID) ? LibraryListItem.pageTopID : request.entryID
        model.libraryReveal = nil
    }

    private func rename(_ entry: LibraryEntry) {
        renameDraft = LibraryEntryDisplay.listTitle(for: entry, showsAITitle: model.settings.showAITitles)
        renamingEntry = entry
    }

    private var folderShelf: AnyView? {
        shelfFolders.isEmpty ? nil : AnyView(FolderShelf(folders: shelfFolders, rowLimit: 2))
    }

    private var pageTopInList: some View {
        pageTop(showsIntake: true)
            .padding(.top, DS.Layout.pageTopInList)
            .padding(.bottom, DS.Spacing.regular)
    }

    @ViewBuilder
    private func entries(proxy: ScrollViewProxy) -> some View {
        if model.settings.libraryLayout == .grid {
            LibraryGrid(
                items: rowItems,
                selection: $selection,
                rename: rename,
                pendingBulkDelete: $pendingBulkDelete,
                focus: focus,
                title: pageTitle,
                titleScrolledAway: $titleInToolbar,
                drivesBand: !isCovered,
                revealTarget: $revealTarget,
                afterPinned: folderShelf,
                top: pageTopInList
            )
        } else {
            LibraryRowList(
                items: rowItems,
                selection: $selection,
                detail: .excerpt,
                animatesRows: animatesRows,
                rename: rename,
                pendingBulkDelete: $pendingBulkDelete,
                focus: focus,
                focusKey: .browse,
                shelf: shelfRows,
                titleScrolledAway: $titleInToolbar,
                scrollToPageTop: { proxy.scrollTo(LibraryListItem.pageTopID, anchor: .top) },
                drivesBand: !isCovered,
                afterPinned: folderShelf,
                top: pageTopInList
            )
            .background { RevealScroll(proxy: proxy, target: $revealTarget) }
        }
    }

    var body: some View {
        Group {
            if emptyKind == .none {
                ScrollViewReader { proxy in
                    entries(proxy: proxy)
                        .toolbar {
                            if !isCovered {
                                ToolbarItem(placement: .principal) {
                                    CompactPageTitle(
                                        title: pageTitle,
                                        count: shownTotals.count,
                                        isShown: $titleInToolbar,
                                        hidden: false
                                    )
                                }
                                .sharedBackgroundVisibility(.hidden)
                            }
                        }
                        .background { FailureScroll(proxy: proxy, titleScrolledAway: titleInToolbar) }
                }
            } else {
                VStack(spacing: 0) {
                    pageTop(showsIntake: !showsHero)
                        .padding(.horizontal, DS.Spacing.large)
                        .readingColumnMargins()
                        .padding(.top, DS.Layout.pageTop)
                    emptyContent
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onGeometryChange(for: Int.self) {
            RecentShelfRules.tileCount(contentWidth: EntryRowMetrics.shelfWidth(paneWidth: $0.size.width))
        } action: { tiles in
            guard tiles != shelfTiles else { return }
            shelfTiles = tiles
            recomputeEntries()
        }
        .onAppear { recomputeEntries(with: keepFiltersThatMatch(in: category)) }
        // Later than onAppear's first fill, so the rows the route opens with don't animate in.
        .task { animatesRows = true }
        .onChange(of: model.libraryVersion) { _, _ in recomputeEntries() }
        .onChange(of: model.libraryReveal) { _, request in
            if request != nil { recomputeEntries() }
        }
        .onChange(of: model.libraryFolders) { _, _ in recomputeEntries() }
        .onChange(of: model.folderSummaries) { _, _ in recomputeShelfFolders() }
        .onChange(of: model.labels.labelFilter) { _, _ in recomputeEntries() }
        .onChange(of: model.languageFilter) { _, _ in recomputeEntries() }
        .onChange(of: model.dateRangeFilter) { _, _ in recomputeEntries() }
        .onChange(of: model.personFilter) { _, _ in recomputeEntries() }
        .onChange(of: model.libraryBundleSizesVersion) { _, _ in recomputeEntries() }
        .onChange(of: model.libraryExcerptsVersion) { _, _ in recomputeEntries() }
        .onChange(of: model.settings.libraryGroupsByDate) { _, _ in recomputeEntries() }
        .onChange(of: model.settings.libraryLayout) { _, _ in
            recomputeEntries()
            if !isCovered { DispatchQueue.main.async { focus.wrappedValue = .browse } }
        }
        // Skips when the version handler above already recomputed for a non-empty first scan, in the same turn.
        .onChange(of: model.libraryLoaded) { _, _ in
            guard libraryLoaded != model.libraryLoaded else { return }
            recomputeEntries()
        }
        .onChange(of: category) { _, newCategory in recomputeEntries(with: keepFiltersThatMatch(in: newCategory)) }
        .onChange(of: folder) { _, _ in recomputeEntries(with: keepFiltersThatMatch(in: category)) }
        // Headers and row times are written when the groups are built, so midnight has to rewrite them.
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in
            recomputeEntries()
        }
        // The one input no entry carries, so no row notices it changed on its own.
        .onReceive(NotificationCenter.default.publisher(for: NSLocale.currentLocaleDidChangeNotification)) { _ in
            model.libraryBrowseDisplays.removeAll()
            recomputeEntries()
        }
        .modifier(LibraryListAlerts(
            selection: $selection,
            pendingBulkDelete: $pendingBulkDelete,
            renamingEntry: $renamingEntry,
            renameDraft: $renameDraft,
            entryOrder: { LibraryListItem.entryOrder(of: rowItems, shelf: shelfRows.map(\.id)) }
        ))
        .background { LibraryListMenusPublisher(listShows: pageCount > 0) }
    }

    @ViewBuilder
    private var emptyContent: some View {
        if showsHero {
            heroState
        } else if emptyKind == .emptyLibrary, let folder = model.folderPage {
            folderEmptyState(folder)
        } else if emptyKind == .emptyLibrary, let category {
            emptyState(of: category)
        } else {
            noMatchesState
        }
    }

    /// The hero on an empty library says what the header's settings chip would, so the chip stands aside for it.
    private func pageTop(showsIntake: Bool) -> some View {
        @Bindable var model = model
        @Bindable var labels = model.labels
        let personPage = category == nil && folder == nil ? selectedPerson : nil
        let folderPage = model.folderPage
        let lastChange = folderPage == nil ? nil : shownTotals.lastChange.map { FolderCardCopy.lastChange($0) }
        return VStack(alignment: .leading, spacing: 0) {
            if let folderPage, folderPage.parentID != nil {
                FolderBreadcrumbs(folderID: folderPage.id)
                    .padding(.bottom, DS.Spacing.tight)
            }
            LibraryPageHeader(
                title: pageTitle,
                subtitle: LibraryPageHeader.subtitle(
                    count: shownTotals.count, totalSeconds: shownTotals.seconds, category: category,
                    isMe: personPage?.isMe == true, lastChange: lastChange
                ),
                spokenSubtitle: LibraryPageHeader.spokenSubtitle(
                    count: shownTotals.count, totalSeconds: shownTotals.seconds, category: category,
                    isMe: personPage?.isMe == true, lastChange: lastChange
                ),
                subtitleHelp: shownTotals.bytes > 0
                    ? String(localized: "Total size: \(AppFormat.byteSize(shownTotals.bytes))") : nil,
                personPage: personPage,
                folderPage: folderPage,
                filters: LibraryFilterBar(
                    labelFilter: $labels.labelFilter,
                    languageFilter: $model.languageFilter,
                    dateRangeFilter: $model.dateRangeFilter,
                    personFilter: personFilterBinding,
                    labelOptions: model.knownLabels(in: category, folder: folder),
                    languageOptions: model.knownLanguages(in: category, folder: folder),
                    peopleOptions: model.knownPeople(in: category, folder: folder),
                    hidesPeople: personPage != nil
                ),
                showsListControls: pageCount > 0,
                showsDictationsPicker: category == .dictation && model.dictationHistoryAllowed,
                showsIntakeSettings: showsIntake,
                offersShortcuts: category == nil && folder == nil && model.personFilter == nil,
                isCovered: isCovered,
                selection: $selection,
                pendingBulkDelete: $pendingBulkDelete
            )
            if category == nil, folder == nil, model.personFilter == nil, emptyKind == .none {
                LibraryShortcutRow()
            }
            if category == nil, folder == nil, model.personFilter == nil {
                UpcomingMeetingsShelf()
            }
            if let folderPage {
                let subfolders = model.libraryFolders.children(of: folderPage.id)
                if !subfolders.isEmpty {
                    FolderShelf(folders: subfolders)
                }
            }
            LibraryFailureBanner(insets: EdgeInsets(top: DS.Spacing.regular, leading: 0, bottom: 0, trailing: 0))
        }
    }

    private var heroState: some View {
        OpticalCentre {
            EmptyLibraryHero()
        }
        .padding(.horizontal, DS.Spacing.large)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func emptyState(of category: EntryCategory) -> some View {
        let saved = category == .dictation && model.dictationHistoryAllowed
        return EmptyStateView(
            systemImage: DS.categorySymbol(for: category),
            title: saved ? LocalizedStringKey("No Saved Dictations") : LocalizedStringKey(LibraryListContent.emptyTitle(for: category)),
            message: saved
                ? LocalizedStringKey("Choose Save to Library on a dictation to keep it with your transcripts.")
                : LibraryListContent.emptyMessage(for: category)
        ) {
            let actions = saved ? [] : LibraryListContent.emptyActions(for: category, features: model.features)
            ForEach(Array(actions.enumerated()), id: \.offset) { index, action in
                Button {
                    perform(action)
                } label: {
                    Label(action.title, systemImage: action.systemImage)
                }
                .buttonStyle(DSPillButtonStyle(kind: index == 0 ? .primary : .secondary))
                .disabled(!LibraryListContent.isAvailable(action, in: model))
                .axLeaf(action.axLeaf)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .axBranch("Empty")
    }

    /// The filters (a person's page counts) are what emptied it. Offering "Record" here would be a lie.
    private var noMatchesState: some View {
        EmptyStateView(
            systemImage: "line.3.horizontal.decrease.circle",
            title: LocalizedStringKey(NoResultsView.title),
            message: "No transcripts match these filters."
        ) {
            Button("Clear Filters") {
                LibraryListContent.clearFilters(
                    labelFilter: &model.labels.labelFilter,
                    languageFilter: &model.languageFilter,
                    dateRangeFilter: &model.dateRangeFilter,
                    personFilter: &model.personFilter
                )
            }
            .buttonStyle(DSPillButtonStyle(kind: .primary))
            .axLeaf("Button.ClearFilters")
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .axBranch("Empty")
    }

    private func perform(_ action: LibraryEmptyAction) {
        switch action {
        case .recordMicrophone: model.startRecording(source: .microphone)
        case .recordSystemAudio: model.startRecording(source: .systemAudio)
        case .startDictation: model.startDictationFromIntent()
        case .meetingSettings: model.openSettings(route: .recordMeetings)
        case .dictationSettings: model.openSettings(route: .dictation)
        }
    }

    private var selectedPerson: Person? {
        model.personFilter.flatMap(model.peopleController.person(id:))
    }

    private var pageTitle: String {
        LibraryPageHeader.title(
            category: category, personName: selectedPerson?.name, folderName: model.folderPage?.name, labelName: model.labels.labelFilter
        )
    }

    private func folderEmptyState(_ folder: LibraryFolder) -> some View {
        let hasSubfolders = !model.libraryFolders.children(of: folder.id).isEmpty
        return EmptyStateView(
            systemImage: folder.symbolName,
            title: hasSubfolders
                ? LocalizedStringKey("No Transcripts in “\(folder.name)” Itself")
                : LocalizedStringKey("“\(folder.name)” Is Empty"),
            message: "Drag transcripts here, or drop audio and video files to transcribe them into this folder."
        ) {
            Button {
                model.presentOpenPanel(into: folder.id)
            } label: {
                Label("Open Files…", systemImage: DS.Symbol.openFiles)
            }
            .buttonStyle(DSPillButtonStyle(kind: .primary))
            .axLeaf("Button.OpenFiles")
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .axBranch("Empty")
    }
}

/// Its own view, so a phase change repaints the banner and never the rows under it.
struct LibraryFailureBanner: View {
    // Optional: AppKit can build a List cell after SwiftUI tore the List down, and a required read traps "No Observable object of type AppModel found".
    @Environment(AppModel.self) private var model: AppModel?
    var insets = EdgeInsets()

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var failureMessage: String? {
        if case .failed(let message) = model?.phase { return message }
        return nil
    }

    var body: some View {
        Group {
            if let failureMessage {
                ErrorBanner(message: failureMessage)
                    .padding(insets)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(reduceMotion ? nil : DS.Motion.listRows, value: failureMessage)
    }
}

/// Brings a page's first row back on screen when a failure lands and the title has scrolled away, so its banner is seen; with the title in view the page stays put.
private struct RevealScroll: View {
    let proxy: ScrollViewProxy
    @Binding var target: LibraryEntry.ID?

    var body: some View {
        Color.clear
            .onChange(of: target) { _, id in
                guard let id else { return }
                proxy.scrollTo(id, anchor: id == LibraryListItem.pageTopID ? .top : .center)
                target = nil
            }
    }
}

struct FailureScroll: View {
    @Environment(AppModel.self) private var model
    let proxy: ScrollViewProxy
    let titleScrolledAway: Bool

    var body: some View {
        Color.clear
            .onChange(of: failureMessage) { _, message in
                guard message != nil, titleScrolledAway else { return }
                proxy.scrollTo(LibraryListItem.pageTopID, anchor: .top)
            }
    }

    private var failureMessage: String? {
        if case .failed(let message) = model.phase { return message }
        return nil
    }
}

extension LibraryEmptyAction {
    var title: LocalizedStringKey {
        switch self {
        case .recordMicrophone: return "Record"
        case .recordSystemAudio: return "Record System Audio"
        case .startDictation: return "Start Dictation"
        case .meetingSettings: return "Set Up Meeting Recording"
        case .dictationSettings: return "Dictation Settings"
        }
    }

    var systemImage: String {
        switch self {
        case .recordMicrophone: return DS.Symbol.microphone
        case .recordSystemAudio: return DS.Symbol.systemAudio
        case .startDictation: return DS.categorySymbol(for: .dictation)
        case .meetingSettings, .dictationSettings: return "gearshape"
        }
    }

    var axLeaf: String {
        switch self {
        case .recordMicrophone: return "Record"
        case .recordSystemAudio: return "RecordSystemAudio"
        case .startDictation: return "StartDictation"
        case .meetingSettings: return "MeetingSettings"
        case .dictationSettings: return "DictationSettings"
        }
    }
}

/// The source key, not a `LocalizedStringKey`, so callers can both show it and interpolate it into a sentence.
func libraryCategoryName(_ category: EntryCategory) -> String {
    switch category {
    case .transcription: return "Transcriptions"
    case .meeting: return "Meetings"
    case .dictation: return "Dictations"
    }
}
