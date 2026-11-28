import Foundation
import Observation
import ParolaCore

/// The ⌘K palette's state and keys. It reads and acts through a `PaletteBackend`, so the keyboard flow runs on a stub.
@MainActor
@Observable
final class PaletteModel {
    enum Host: Hashable {
        case main
        case entry(String)
    }

    static let debounce = Duration.milliseconds(60)

    private(set) var host: Host?
    private(set) var chips: [LibrarySearchQuery.Token] = []
    private(set) var draft = ""
    private(set) var layout = PaletteLayout()
    private(set) var selectedID: String?
    private(set) var narrowed: PaletteGroup?
    private(set) var hasSearched = false

    @ObservationIgnored private let backend: any PaletteBackend
    @ObservationIgnored private let recents: RecentSearchStore
    @ObservationIgnored private let clock: any Clock<Duration>
    @ObservationIgnored private var answer: PaletteAnswer?
    @ObservationIgnored private var completions: [LibrarySearchSuggestion] = []
    @ObservationIgnored private var commands: [AppCommand] = []
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var refreshTask: Task<Void, Never>?

    init(backend: any PaletteBackend, recents: RecentSearchStore, clock: any Clock<Duration> = ContinuousClock()) {
        self.backend = backend
        self.recents = recents
        self.clock = clock
    }

    var isPresented: Bool { host != nil }

    /// The toolbar field shares the palette's list of recent searches.
    func noteRecent(_ query: String) {
        recents.note(query)
    }

    var queryText: String { LibrarySearchQuery.compose(chips, text: draft) }

    var hasQuery: Bool { !queryText.isEmpty }

    var rows: [PaletteRow] { layout.rows }

    var selectedRow: PaletteRow? { rows.first { $0.id == selectedID } }

    var isEmptyResult: Bool { hasQuery && hasSearched && layout.sections.isEmpty }

    // MARK: - Presenting

    func present(in host: Host) {
        refreshTask?.cancel()
        self.host = host
        chips = []
        draft = ""
        narrowed = nil
        answer = nil
        completions = []
        hasSearched = false
        showEmptyState()
    }

    func dismiss() {
        refreshTask?.cancel()
        generation += 1
        host = nil
    }

    func windowClosed(_ id: String) {
        if host == .entry(id) { dismiss() }
    }

    // MARK: - Typing

    func setDraft(_ text: String) {
        let settled = SearchTokenInput.settle(chips: chips, text: text)
        guard settled.chips != chips || settled.text != draft else { return }
        chips = settled.chips
        draft = settled.text
        textChanged()
    }

    func removeChip(_ token: LibrarySearchQuery.Token) {
        chips.removeAll { $0 == token }
        textChanged()
    }

    func setQuery(_ text: String) {
        let parsed = LibrarySearchQuery(text)
        chips = parsed.tokens
        var rest = text
        for token in parsed.tokens { rest = rest.replacingOccurrences(of: token.text, with: " ") }
        draft = LibrarySearchQuery(rest).hasText ? rest.trimmingCharacters(in: .whitespaces) : ""
        textChanged()
    }

    private func textChanged() {
        selectedID = nil
        scheduleRefresh()
    }

    private func scheduleRefresh() {
        refreshTask?.cancel()
        guard hasQuery else {
            generation += 1
            showEmptyState()
            return
        }
        let clock = clock
        refreshTask = Task { [weak self] in
            try? await Task.sleep(for: Self.debounce, clock: clock)
            guard !Task.isCancelled else { return }
            await self?.refreshNow()
        }
    }

    func refreshNow() async {
        generation += 1
        let mine = generation
        let text = queryText
        commands = backend.commands()
        guard !text.isEmpty else {
            showEmptyState()
            return
        }
        let context = SearchTokenInput.completionContext(in: draft)
        let found = await backend.answer(for: text)
        let suggestions = if let context { await backend.completions(forToken: context.token, prefix: context.prefix) } else { [LibrarySearchSuggestion]() }
        guard mine == generation, isPresented else { return }
        answer = found
        completions = suggestions
        hasSearched = true
        rebuild(selecting: selectedID)
    }

    private func showEmptyState() {
        commands = backend.commands()
        answer = nil
        completions = []
        hasSearched = false
        rebuild(selecting: nil)
    }

    private func rebuild(selecting wanted: String?) {
        let input = PaletteInput(
            text: queryText, answer: answer, completions: completions, commands: commands, recents: recents.queries,
            recentEntries: hasQuery ? [] : backend.recentEntries(limit: PaletteBuilder.rowCap), narrowed: narrowed,
            info: { [backend] in backend.entryInfo($0) }
        )
        layout = PaletteBuilder.layout(input)
        narrowed = layout.narrowed
        let selectable = rows.filter(\.isEnabled)
        selectedID = selectable.contains { $0.id == wanted } ? wanted : selectable.first?.id
    }

    // MARK: - Keys

    @discardableResult
    func handle(_ key: PaletteKey) -> Bool {
        switch key {
        case .up: move(-1)
        case .down: move(1)
        case .tab: tab()
        case .backtab: widen()
        case .escape: dismiss()
        case .deleteBackward: return chipBackToText()
        case .open(let how): activate(how)
        }
        return true
    }

    func select(_ id: String) {
        guard rows.contains(where: { $0.id == id && $0.isEnabled }) else { return }
        selectedID = id
    }

    private func move(_ step: Int) {
        let selectable = rows.filter(\.isEnabled)
        guard !selectable.isEmpty else { return }
        guard let current = selectable.firstIndex(where: { $0.id == selectedID }) else {
            selectedID = (step > 0 ? selectable.first : selectable.last)?.id
            return
        }
        selectedID = selectable[(current + step + selectable.count) % selectable.count].id
    }

    private func tab() {
        if let row = selectedRow, case .complete = row.action {
            activate(.here)
            return
        }
        guard narrowed == nil, let group = selectedRow?.group, group.canNarrow else { return }
        narrowed = group
        rebuild(selecting: selectedID)
    }

    func narrow(to group: PaletteGroup?) {
        guard narrowed != group else { return }
        narrowed = group
        rebuild(selecting: nil)
    }

    private func widen() {
        guard narrowed != nil else { return }
        narrowed = nil
        rebuild(selecting: selectedID)
    }

    private func chipBackToText() -> Bool {
        guard draft.isEmpty, let last = chips.last else { return false }
        chips.removeLast()
        draft = last.text
        textChanged()
        return true
    }

    // MARK: - Opening

    func activate(_ how: PaletteOpening) {
        guard let row = selectedRow, row.isEnabled else { return }
        switch row.action {
        case .open(let target, let forced):
            let query = queryText
            recents.note(query)
            dismiss()
            let opening = forced ?? (target.honorsOpening ? how : .here)
            backend.open(target, how: opening, query: query)
        case .command(let id):
            guard let command = commands.first(where: { $0.id == id }) else { return }
            dismiss()
            command.run()
        case .refill(let query):
            setQuery(query)
        case .clearRecents:
            recents.clear()
            rebuild(selecting: nil)
        case .complete(let token):
            draft = SearchTokenInput.removingLastWord(of: draft)
            if !chips.contains(token) { chips.append(token) }
            textChanged()
        }
    }
}
