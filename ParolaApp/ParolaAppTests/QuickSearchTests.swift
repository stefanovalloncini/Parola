import Foundation
import Testing
@testable import Parola
import ParolaCore
import ParolaTestSupport

@MainActor
@Suite("Quick search palette")
struct QuickSearchTests {
    /// A clock whose sleeps outlast the test, so the typing debounce never fires on its own.
    private struct HeldClock: Clock {
        typealias Instant = ContinuousClock.Instant
        var now: Instant { ContinuousClock().now }
        var minimumResolution: Duration { .nanoseconds(1) }
        func sleep(until deadline: Instant, tolerance: Duration?) async throws {
            try await Task.sleep(for: .seconds(3600))
        }
    }

    private final class StubBackend: PaletteBackend {
        var answerToGive = PaletteAnswer()
        var suggestions: [LibrarySearchSuggestion] = []
        var opened: [(target: PaletteTarget, how: PaletteOpening, query: String)] = []
        var ran: [String] = []
        var commandList: [AppCommand] = []

        func answer(for query: String) async -> PaletteAnswer { answerToGive }
        func completions(forToken token: String, prefix: String) async -> [LibrarySearchSuggestion] { suggestions }
        func entryInfo(_ id: String) -> PaletteEntryInfo? { PaletteEntryInfo(id: id, title: "Title \(id)", meta: "today") }
        func recentEntries(limit: Int) -> [PaletteEntryInfo] { ["r1", "r2"].compactMap(entryInfo) }
        func commands() -> [AppCommand] { commandList }
        func open(_ target: PaletteTarget, how: PaletteOpening, query: String) { opened.append((target, how, query)) }
    }

    private let hit = LibrarySearchHit(
        segmentIndex: 4, seconds: 761, textOffset: 120, word: "Anna", snippet: "Anna asked for the budget", highlights: [.init(start: 0, length: 4)]
    )

    private let laterHit = LibrarySearchHit(
        segmentIndex: 9, seconds: 1210, textOffset: 480, word: "Anna", snippet: "then Anna left", highlights: [.init(start: 5, length: 4)]
    )

    private func entry(_ id: String, titleMatch: Bool, hits: [LibrarySearchHit] = []) -> CoreSearchResults.Entry {
        .init(
            entryID: id, isPartial: false, matchedTerms: 1, titleMatch: titleMatch, titleHighlights: titleMatch ? [.init(start: 0, length: 3)] : [],
            inTranscript: !hits.isEmpty, hitCount: hits.count, hits: hits, hasDetail: true, firstHit: nil
        )
    }

    private func suggestion(_ kind: LibrarySearchQuery.Token.Kind, _ name: String) -> LibrarySearchSuggestion {
        .init(token: .init(kind: kind, value: name), name: name, recordingCount: 3)
    }

    private func make(commands: [String] = []) -> (PaletteModel, StubBackend, RecentSearchStore) {
        let backend = StubBackend()
        backend.answerToGive = {
            var answer = PaletteAnswer()
            answer.entries = [entry("a", titleMatch: true), entry("b", titleMatch: false, hits: [hit, laterHit])]
            answer.recordingCount = 2
            answer.titleMatchCount = 1
            answer.transcriptHitCount = 2
            answer.people = [suggestion(.person, "Anna Moretti")]
            answer.folders = [suggestion(.folder, "Annual review")]
            answer.labels = [suggestion(.label, "annuncio")]
            return answer
        }()
        backend.commandList = commands.map { title in
            AppCommand(id: title, title: title, symbol: "gearshape") { [unowned backend] in backend.ran.append(title) }
        }
        let recents = RecentSearchStore(defaults: temporaryDefaults())
        let palette = PaletteModel(backend: backend, recents: recents, clock: HeldClock())
        palette.present(in: .main)
        return (palette, backend, recents)
    }

    private func type(_ text: String, into palette: PaletteModel) async {
        palette.setDraft(text)
        await palette.refreshNow()
    }

    private func move(_ palette: PaletteModel, to id: String) {
        palette.select(id)
        #expect(palette.selectedID == id)
    }

    // MARK: - Recents

    @Test("recent searches keep eight, drop repeats and empty on Clear")
    func recentsCapDedupeClear() {
        var recents = RecentSearches()
        for number in 1...10 { recents.note("search \(number)") }
        #expect(recents.queries.count == 8)
        #expect(recents.queries.first == "search 10")
        recents.note("Search 5")
        #expect(recents.queries.count == 8)
        #expect(recents.queries.first == "Search 5")
        recents.note("  ")
        #expect(recents.queries.count == 8)
        recents.clear()
        #expect(recents.queries.isEmpty)
    }

    @Test("recent searches survive a relaunch and Clear removes them from defaults")
    func recentsPersist() {
        let defaults = temporaryDefaults()
        let store = RecentSearchStore(defaults: defaults)
        store.note("budget")
        store.note("person:Anna")
        #expect(RecentSearchStore(defaults: defaults).queries == ["person:Anna", "budget"])
        store.clear()
        #expect(RecentSearchStore(defaults: defaults).queries.isEmpty)
    }

    // MARK: - Keys

    @Test("the arrows walk across groups and wrap")
    func arrowsCrossGroups() async {
        let (palette, _, _) = make()
        await type("ann", into: palette)
        let groups = palette.rows.map(\.group)
        #expect(groups == [.recordings, .transcripts, .people, .folders, .labels, .commands, .commands, .commands, .results])
        #expect(palette.selectedRow?.group == .recordings)
        palette.handle(.down)
        #expect(palette.selectedRow?.group == .transcripts)
        palette.handle(.down)
        #expect(palette.selectedRow?.group == .people)
        palette.handle(.up)
        palette.handle(.up)
        palette.handle(.up)
        #expect(palette.selectedRow?.group == .results)
        palette.handle(.down)
        #expect(palette.selectedRow?.group == .recordings)
    }

    @Test("Tab narrows to the selected row's group and Shift-Tab widens again")
    func tabNarrowsAndWidens() async {
        let (palette, _, _) = make()
        await type("ann", into: palette)
        palette.select("hit:b:4")
        palette.handle(.tab)
        #expect(palette.narrowed == .transcripts)
        #expect(Set(palette.layout.sections.map(\.group)) == [.transcripts])
        #expect(palette.layout.strip.first?.group == nil)
        #expect(palette.selectedID == "hit:b:4")
        palette.handle(.backtab)
        #expect(palette.narrowed == nil)
        #expect(palette.layout.sections.count > 1)
        #expect(palette.selectedID == "hit:b:4")
    }

    @Test("Return opens each kind of row through the right call")
    func returnOnEachKind() async {
        let (palette, backend, recents) = make(commands: ["Open Settings"])
        await type("ann", into: palette)

        let cases: [(id: String, target: PaletteTarget)] = [
            ("rec:a", .recording("a")),
            ("hit:b:4", .hit("b", hit)),
            ("person:Anna Moretti", .person("Anna Moretti")),
            ("folder:Annual review", .folder("Annual review")),
            ("label:annuncio", .label("annuncio")),
            ("all", .allResults("ann")),
            ("top:export", .exportRecording("a")),
        ]
        for (id, target) in cases {
            palette.present(in: .main)
            await type("ann", into: palette)
            move(palette, to: id)
            palette.handle(.open(.here))
            #expect(backend.opened.last?.target == target, "\(id)")
            #expect(backend.opened.last?.how == .here)
            #expect(palette.isPresented == false)
        }
        #expect(recents.queries == ["ann"])
    }

    @Test("Command Return and Option Return open a recording in a window or reveal it, and leave a person alone")
    func modifiedReturn() async {
        let (palette, backend, _) = make()
        await type("ann", into: palette)
        move(palette, to: "rec:a")
        palette.handle(.open(.newWindow))
        #expect(backend.opened.last?.how == .newWindow)

        palette.present(in: .main)
        await type("ann", into: palette)
        move(palette, to: "hit:b:4")
        palette.handle(.open(.reveal))
        #expect(backend.opened.last?.target == .hit("b", hit))
        #expect(backend.opened.last?.how == .reveal)

        palette.present(in: .main)
        await type("ann", into: palette)
        move(palette, to: "person:Anna Moretti")
        palette.handle(.open(.newWindow))
        #expect(backend.opened.last?.how == .here)

        palette.present(in: .main)
        await type("ann", into: palette)
        move(palette, to: "top:window")
        palette.handle(.open(.here))
        #expect(backend.opened.last?.target == .recording("a"))
        #expect(backend.opened.last?.how == .newWindow)
    }

    @Test("a command runs after the palette closes, and a disabled one is skipped by the arrows")
    func commandsRun() async {
        let (palette, backend, recents) = make(commands: ["Open Settings", "Show Scratchpad"])
        backend.commandList[1] = AppCommand(id: "Show Scratchpad", title: "Show Scratchpad", symbol: "x", isEnabled: false) {}
        await type("s", into: palette)
        #expect(palette.rows.first?.id == "cmd:Show Scratchpad")
        #expect(palette.selectedID == "cmd:Open Settings")
        palette.handle(.down)
        #expect(palette.selectedRow?.isEnabled == true)
        palette.select("cmd:Open Settings")
        palette.handle(.open(.here))
        #expect(backend.ran == ["Open Settings"])
        #expect(palette.isPresented == false)
        #expect(recents.queries.isEmpty)
    }

    @Test("the empty palette lists recents, recent recordings and commands, and Clear empties the recents")
    func emptyState() async {
        let (palette, _, recents) = make(commands: ["New Recording"])
        recents.note("budget")
        palette.present(in: .main)
        #expect(palette.layout.sections.map(\.group) == [.recentSearches, .recentRecordings])
        move(palette, to: "clear")
        palette.handle(.open(.here))
        #expect(recents.queries.isEmpty)
        #expect(palette.isPresented)
        #expect(palette.layout.sections.map(\.group) == [.recentRecordings])
    }

    @Test("a recent search refills the field and keeps the palette open")
    func recentRefills() async {
        let (palette, _, recents) = make()
        recents.note("person:Anna budget")
        palette.present(in: .main)
        move(palette, to: "recent:person:Anna budget")
        palette.handle(.open(.here))
        #expect(palette.isPresented)
        #expect(palette.chips == [.init(kind: .person, value: "Anna")])
        #expect(palette.draft == "budget")
    }

    // MARK: - Chips

    @Test("a typed token becomes a chip on space, and Delete on an empty field turns it back into text")
    func chipsRoundTrip() async {
        let (palette, _, _) = make()
        await type("person:\"Anna Moretti\" budget", into: palette)
        #expect(palette.chips.isEmpty)
        await type("person:\"Anna Moretti\" ", into: palette)
        #expect(palette.chips == [.init(kind: .person, value: "Anna Moretti")])
        #expect(palette.draft == "")
        #expect(palette.handle(.deleteBackward))
        #expect(palette.chips.isEmpty)
        #expect(palette.draft == "person:\"Anna Moretti\"")
        await type("after:nonsense ", into: palette)
        #expect(palette.chips.isEmpty)
        #expect(palette.handle(.deleteBackward) == false)
    }

    @Test("a completion row turns the word under the caret into a chip")
    func completionAcceptsAsChip() async {
        let (palette, backend, _) = make()
        backend.suggestions = [suggestion(.person, "Anna Moretti")]
        await type("budget person:an", into: palette)
        #expect(palette.rows.first?.kind == .completion)
        palette.handle(.tab)
        #expect(palette.chips == [.init(kind: .person, value: "Anna Moretti")])
        #expect(palette.draft == "budget")
    }
}
