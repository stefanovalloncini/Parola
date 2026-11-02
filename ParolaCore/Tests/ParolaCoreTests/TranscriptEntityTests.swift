import Foundation
import Testing
@testable import ParolaCore

@Suite("Transcript entity")
struct TranscriptEntityTests {
    private func makeStore() throws -> LibraryStore {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("parola-entity-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return LibraryStore(libraryURL: url, extraIndexer: nil)
    }

    @discardableResult
    private func addEntry(_ store: LibraryStore, title: String, text: String, summary: String? = nil) async throws -> LibraryEntry {
        var transcript = Transcript(
            segments: [TranscriptSegment(id: 0, start: 0, end: 1, text: text)],
            language: "en",
            modelName: "tiny"
        )
        if let summary { transcript.summary = Summary(text: summary) }
        return try await store.add(transcript: transcript, audioSource: nil, title: title)
    }

    @Test("search finds a transcript by a spoken word and by its summary")
    func searchByWordsAndSummary() async throws {
        guard #available(macOS 26.0, iOS 26.0, *) else { return }
        let store = try makeStore()
        let budget = try await addEntry(store, title: "Monday call", text: "we went over the budget line by line")
        let planning = try await addEntry(store, title: "Planning", text: "nothing relevant here", summary: "Agreed the hiring roadmap")

        let byWord = await TranscriptEntityLookup.search("budget", in: .init(store: store, rescan: false))
        #expect(byWord.map(\.id) == [budget.id])
        let bySummary = await TranscriptEntityLookup.search("roadmap", in: .init(store: store, rescan: false))
        #expect(bySummary.map(\.id) == [planning.id])
    }

    @Test("a trashed transcript no longer resolves")
    func trashedEntryDoesNotResolve() async throws {
        guard #available(macOS 26.0, iOS 26.0, *) else { return }
        let store = try makeStore()
        let kept = try await addEntry(store, title: "Kept", text: "alpha")
        let trashed = try await addEntry(store, title: "Trashed", text: "alpha")
        try await store.delete(trashed.id)

        let resolved = await TranscriptEntityLookup.entities(for: [kept.id, trashed.id, "missing"], in: .init(store: store, rescan: false))
        #expect(resolved.map(\.id) == [kept.id])
        let found = await TranscriptEntityLookup.search("alpha", in: .init(store: store, rescan: false))
        #expect(found.map(\.id) == [kept.id])
        await #expect(throws: ParolaIntentError.transcriptNotFound) {
            _ = try await TranscriptEntityLookup.text(of: trashed.id, in: .init(store: store, rescan: false))
        }
    }

    @Test("suggestions are newest first and capped")
    func suggestedIsNewestFirstAndCapped() async throws {
        guard #available(macOS 26.0, iOS 26.0, *) else { return }
        let store = try makeStore()
        var ids: [String] = []
        for index in 0..<(TranscriptEntityLookup.suggestedLimit + 3) {
            ids.append(try await addEntry(store, title: "Entry \(index)", text: "text \(index)").id)
        }
        let suggested = await TranscriptEntityLookup.suggested(in: .init(store: store, rescan: false))
        #expect(suggested.count == TranscriptEntityLookup.suggestedLimit)
        #expect(suggested.first?.id == ids.last)
        #expect(zip(suggested, suggested.dropFirst()).allSatisfy { $0.date >= $1.date })
    }

    @Test("Get Summary on a transcript without one throws a plain error")
    func missingSummaryThrows() async throws {
        guard #available(macOS 26.0, iOS 26.0, *) else { return }
        let store = try makeStore()
        let entry = try await addEntry(store, title: "No summary", text: "hello")

        await #expect(throws: ParolaIntentError.noSummary(title: "No summary")) {
            _ = try await TranscriptEntityLookup.summary(of: entry.id, in: .init(store: store, rescan: false))
        }
        let stored = try await TranscriptEntityLookup.storedSummary(of: entry.id, in: .init(store: store, rescan: false))
        #expect(stored == nil)
    }
}
