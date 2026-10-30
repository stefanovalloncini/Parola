import Testing
import Foundation
@testable import ParolaCore

@Suite("Library search tokens, AND matching, hits and facets")
struct LibrarySearchTokensTests {
    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }()

    private static func date(_ year: Int, _ month: Int, _ day: Int) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day))!
    }

    private static let now = calendar.date(from: DateComponents(year: 2026, month: 10, day: 30, hour: 12))!

    private static func parse(_ text: String) -> LibrarySearchQuery {
        LibrarySearchQuery(text, now: now, calendar: calendar)
    }

    private func makeStore() throws -> (LibraryStore, URL) {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("parola-search-tokens-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return (LibraryStore(libraryURL: url, extraIndexer: nil), url)
    }

    private func add(
        _ store: LibraryStore, title: String? = nil, segments: [String], language: String = "en", folder: UUID? = nil
    ) async throws -> LibraryEntry {
        let transcript = Transcript(
            segments: segments.enumerated().map { TranscriptSegment(id: $0.offset, start: Double($0.offset) * 10, end: Double($0.offset) * 10 + 5, text: $0.element) },
            language: language,
            modelName: "tiny"
        )
        return try await store.add(transcript: transcript, audioSource: nil, title: title, folderID: folder)
    }

    @Test("the parser reads tokens, quotes, unknown keys and dates", arguments: [
        ("person:anna budget", "budget", [], ["person:anna"]),
        ("person:\"Anna Moretti\" budget", "budget", [], ["person:\"Anna Moretti\""]),
        ("budget \"weekly sync\" label:Work", "budget", ["weekly sync"], ["label:Work"]),
        ("foo:bar budget", "foo:bar budget", [], []),
        ("person: budget", "person: budget", [], []),
        ("after:nonsense", "after:nonsense", [], []),
        ("after:2026-02-30", "after:2026-02-30", [], []),
        ("lang:italian", "lang:italian", [], []),
        ("in:titles IN:Titles lang:IT", "", [], ["in:titles", "lang:it"]),
        ("folder:\"Clients/Acme\" in:transcripts", "", [], ["folder:Clients/Acme", "in:transcripts"]),
    ] as [(String, String, [String], [String])])
    func parserTable(input: String, plain: String, phrases: [String], tokens: [String]) {
        let query = Self.parse(input)
        #expect(query.plain == plain)
        #expect(query.phrases == phrases)
        #expect(query.tokens.map(\.text) == tokens)
    }

    @Test("dates are inclusive, absolute or counted back from today")
    func parserDates() {
        let range = Self.parse("after:2026-10-01 before:2026-10-31")
        #expect(range.from == Self.date(2026, 10, 1))
        #expect(range.until == Self.date(2026, 11, 1))
        #expect(Self.parse("after:7d").from == Self.date(2026, 10, 23))
        #expect(Self.parse("after:2w").from == Self.date(2026, 10, 16))
        #expect(Self.parse("after:3m").from == Self.date(2026, 7, 30))
        #expect(Self.parse("after:1y").from == Self.date(2025, 10, 30))
        #expect(Self.parse("before:7d").until == Self.date(2026, 10, 24))
        #expect(Self.parse("after:2026-10-01 after:2026-10-15").from == Self.date(2026, 10, 15))
        #expect(Self.parse("in:titles in:transcripts").scope == nil)
        #expect(Self.parse("in:titles").scope == .titles)
        #expect(LibrarySearchQuery.compose(Self.parse("person:\"Anna Moretti\"").tokens, text: "budget") == "person:\"Anna Moretti\" budget")
    }

    @Test("every plain word must appear, and some of them come back flagged only when nothing holds all")
    func andThenPartial() async throws {
        let (store, url) = try makeStore()
        defer { try? FileManager.default.removeItem(at: url) }
        let both = try await add(store, title: "Plan", segments: ["The Acme budget is approved."])
        let apart = try await add(store, title: "Acme sync", segments: ["Nothing here.", "Later we cover the budget."])
        _ = try await add(store, title: "Lunch", segments: ["Only budget talk."])
        _ = try await add(store, title: "Garden", segments: ["Only Acme talk."])

        let full = await store.results(for: "budget acme")
        #expect(!full.isPartial)
        #expect(Set(full.entries.map(\.entryID)) == [both.id, apart.id])
        #expect(full.entries.allSatisfy { !$0.isPartial && $0.matchedTerms == 2 })

        let some = await store.results(for: "budget zebra")
        #expect(some.isPartial)
        #expect(some.entries.count == 3)
        #expect(some.entries.allSatisfy { $0.isPartial && $0.matchedTerms == 1 })

        #expect(await store.results(for: "zebra giraffe").entries.isEmpty)
        #expect(await store.search("budget acme").count == 2)
    }

    @Test("plain words ignore case and accents in either direction")
    func foldsAccents() async throws {
        let (store, url) = try makeStore()
        defer { try? FileManager.default.removeItem(at: url) }
        let accented = try await add(store, title: "Riunione", segments: ["Perché il caffè è finito?"], language: "it")
        let plain = try await add(store, title: "Meeting", segments: ["Caffe and perche in one line."], language: "it")

        for query in ["perche", "PERCHÉ", "caffe", "caffè"] {
            let found = await store.results(for: query).entries.map(\.entryID)
            #expect(Set(found) == [accented.id, plain.id], "\(query)")
        }
        let hit = try #require(await store.results(for: "perche").entries.first { $0.entryID == accented.id }?.hits.first)
        #expect(hit.word == "Perché")
        #expect(hit.highlights == [.init(start: 0, length: 6)])
    }

    @Test("an entry reports its total hits and at most the cap, in transcript order, with the right counts")
    func hitCapAndCounts() async throws {
        let (store, url) = try makeStore()
        defer { try? FileManager.default.removeItem(at: url) }
        let busy = try await add(store, title: "Budget day", segments: [
            "Budget first.", "Nothing.", "A second budget line.", "Nothing again.", "Third budget, then budget again.", "Budget last.",
        ])
        _ = try await add(store, title: "Garden", segments: ["One budget mention only."])

        let results = await store.results(for: "budget", hitLimit: 3)
        let entry = try #require(results.entries.first { $0.entryID == busy.id })
        #expect(entry.titleMatch)
        #expect(entry.hasDetail)
        #expect(entry.hitCount == 4)
        #expect(entry.hits.count == 3)
        #expect(entry.hits.map(\.segmentIndex) == entry.hits.map(\.segmentIndex).sorted())
        #expect(entry.hits.allSatisfy { $0.seconds == Double($0.segmentIndex) * 10 })
        #expect(results.entries.first?.entryID == busy.id)
        #expect(results.counts == .init(recordings: 2, titleMatches: 1, transcriptRecordings: 2, transcriptHits: 5, hitsAreExact: true))

        let every = try #require(await store.hits(for: [busy.id], query: "budget", limit: nil)[busy.id])
        #expect(every.total == 4)
        #expect(every.hits.map(\.segmentIndex) == [0, 2, 4, 5])
        #expect(every.hits.first?.snippet == "Budget first.")

        let titlesOnly = await store.results(for: "budget in:titles")
        #expect(titlesOnly.entries.map(\.entryID) == [busy.id])
        #expect(titlesOnly.entries.first?.hits.isEmpty == true)
    }

    @Test("folder: takes the folder and its subfolders; label:, lang: and after: narrow the rest")
    func foldersAndFilters() async throws {
        let (store, url) = try makeStore()
        defer { try? FileManager.default.removeItem(at: url) }
        let clients = LibraryFolder(name: "Clients")
        let acme = LibraryFolder(name: "Acme", parentID: clients.id)
        let home = LibraryFolder(name: "Home")
        let context = LibrarySearchContext(folders: LibraryFolderTree(folders: [clients, acme, home]))

        let inClients = try await add(store, title: "A", segments: ["Budget talk."], folder: clients.id)
        let inAcme = try await add(store, title: "B", segments: ["Budget talk."], language: "it", folder: acme.id)
        let inHome = try await add(store, title: "C", segments: ["Budget talk."], folder: home.id)
        let loose = try await add(store, title: "D", segments: ["Budget talk."])
        try await store.setLabels(["Work"], for: inAcme.id)
        let old = Date(timeIntervalSinceNow: -40 * 86_400)
        try ParolaDocument.updateManifest(at: inHome.bundleURL) { $0.createdAt = old }
        await store.dropCaches()

        func ids(_ query: String) async -> Set<String> {
            Set(await store.results(for: query, context: context).entries.map(\.entryID))
        }
        #expect(await ids("budget folder:Clients") == [inClients.id, inAcme.id])
        #expect(await ids("budget folder:acme") == [inAcme.id])
        #expect(await ids("budget folder:Clients/Acme") == [inAcme.id])
        #expect(await ids("folder:Home") == [inHome.id])
        #expect(await ids("budget folder:Nowhere").isEmpty)
        #expect(await ids("budget label:work") == [inAcme.id])
        #expect(await ids("budget lang:it") == [inAcme.id])
        #expect(await ids("budget after:7d") == [inClients.id, inAcme.id, loose.id])
        #expect(await ids("budget before:30d") == [inHome.id])
    }

    @Test("person: matches a prefix and means any of the people it fits; completions list them with their counts")
    func peopleByPrefix() async throws {
        let (store, url) = try makeStore()
        defer { try? FileManager.default.removeItem(at: url) }
        let anna = Person(name: "Anna Moretti")
        let andrea = Person(name: "Andrea Rossi")
        let marco = Person(name: "Marco Bianchi")
        let context = LibrarySearchContext(people: [anna, andrea, marco])

        let withAnna = try await add(store, title: "One", segments: ["Budget talk."])
        let withAndrea = try await add(store, title: "Two", segments: ["Budget talk."])
        let withAndreaToo = try await add(store, title: "Three", segments: ["Budget talk."])
        let withMarco = try await add(store, title: "Four", segments: ["Budget talk."])
        try await store.setSpeakerAssignments(["S1": anna.id], for: withAnna.id)
        try await store.setSpeakerAssignments(["S1": andrea.id], for: withAndrea.id)
        try await store.setSpeakerAssignments(["S1": andrea.id, "S2": marco.id], for: withAndreaToo.id)
        try await store.setSpeakerAssignments(["S1": marco.id], for: withMarco.id)

        func ids(_ query: String) async -> Set<String> {
            Set(await store.results(for: query, context: context).entries.map(\.entryID))
        }
        #expect(await ids("budget person:an") == [withAnna.id, withAndrea.id, withAndreaToo.id])
        #expect(await ids("budget person:anna") == [withAnna.id])
        #expect(await ids("budget person:\"andrea rossi\"") == [withAndrea.id, withAndreaToo.id])
        #expect(await ids("budget person:rossi person:marco") == [withAndreaToo.id])
        #expect(await ids("budget person:zoe").isEmpty)

        let suggested = await store.completions(forToken: "person", prefix: "an", context: context)
        #expect(suggested.map(\.name) == ["Andrea Rossi", "Anna Moretti"])
        #expect(suggested.map(\.recordingCount) == [2, 1])
        #expect(suggested.first?.token.text == "person:\"Andrea Rossi\"")

        let facets = await store.results(for: "marco", context: context).people
        #expect(facets.map(\.name) == ["Marco Bianchi"])
        #expect(facets.first?.recordingCount == 2)
    }
}
