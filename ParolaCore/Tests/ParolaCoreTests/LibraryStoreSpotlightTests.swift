import Foundation
import Testing
@testable import ParolaCore

private actor RecordingIndexer: LibraryIndexer {
    private(set) var indexed: [String] = []
    private(set) var deindexed: [String] = []
    private(set) var texts: [String: String] = [:]

    func index(id: String, title: String, text: String, createdAt: Date) async {
        indexed.append(id)
        texts[id] = text
    }

    func deindex(id: String) async {
        deindexed.append(id)
    }
}

@Suite("LibraryStore Spotlight lifecycle", .tags(.fileSystem))
struct LibraryStoreSpotlightTests {
    private func makeStore(indexer: RecordingIndexer) throws -> LibraryStore {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("parola-spotlight-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        return LibraryStore(libraryURL: tmp, extraIndexer: indexer)
    }

    private func addEntry(to store: LibraryStore) async throws -> LibraryEntry {
        let audio = FileManager.default.temporaryDirectory
            .appendingPathComponent("parola-spotlight-audio-\(UUID().uuidString).wav")
        try Data("RIFFfakeaudio".utf8).write(to: audio)
        let transcript = Transcript(
            segments: [TranscriptSegment(id: 0, start: 0, end: 0.5, text: "private meeting notes")],
            language: "en",
            modelName: "tiny"
        )
        return try await store.add(transcript: transcript, audioSource: audio)
    }

    @Test("soft-deleting an entry removes it from the extra indexer")
    func softDeleteDeindexes() async throws {
        let indexer = RecordingIndexer()
        let store = try makeStore(indexer: indexer)
        let entry = try await addEntry(to: store)
        await store.waitForExtraIndexer()
        #expect(await indexer.indexed == [entry.id])

        try await store.delete(entry.id)
        await store.waitForExtraIndexer()
        #expect(
            await indexer.deindexed == [entry.id],
            "a trashed transcript must leave Spotlight immediately, not after the 30-day purge"
        )
    }

    @Test("a late write into a trashed entry keeps it out of Spotlight")
    func writeToTrashedEntryStaysOut() async throws {
        let indexer = RecordingIndexer()
        let store = try makeStore(indexer: indexer)
        let entry = try await addEntry(to: store)
        try await store.delete(entry.id)

        try await store.mutateTranscript(for: entry.id) { $0.summary = Summary(text: "late recap") }
        try await store.setSummary(Summary(text: "late recap"), for: entry.id)
        await store.waitForExtraIndexer()

        #expect(await indexer.indexed == [entry.id], "only the add indexed it")
        #expect(try await store.load(entry.id).document.transcript.summary?.text == "late recap")
    }

    @Test("restoring a soft-deleted entry re-indexes it")
    func restoreReindexes() async throws {
        let indexer = RecordingIndexer()
        let store = try makeStore(indexer: indexer)
        let entry = try await addEntry(to: store)
        try await store.delete(entry.id)

        try await store.restore(entry.id)
        await store.waitForExtraIndexer()
        #expect(
            await indexer.indexed == [entry.id, entry.id],
            "a restored entry must be searchable again"
        )
        let matches = await store.search("private meeting")
        #expect(matches.map(\.entryID) == [entry.id], "in-app search must find the restored entry")
    }
    private func seedLibrary(texts: [String], deleting deleted: Int = 0) async throws -> (url: URL, active: [LibraryEntry], trashed: [LibraryEntry]) {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("parola-spotlight-pass-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        let seed = LibraryStore(libraryURL: url, extraIndexer: nil)
        var entries: [LibraryEntry] = []
        for text in texts {
            let audio = FileManager.default.temporaryDirectory
                .appendingPathComponent("parola-spotlight-audio-\(UUID().uuidString).wav")
            try Data("RIFFfakeaudio".utf8).write(to: audio)
            let transcript = Transcript(
                segments: [TranscriptSegment(id: 0, start: 0, end: 1, text: text)],
                language: "en",
                modelName: "tiny"
            )
            entries.append(try await seed.add(transcript: transcript, audioSource: audio))
        }
        let trashed = Array(entries.prefix(deleted))
        for entry in trashed { try await seed.delete(entry.id) }
        await seed.flush()
        return (url, Array(entries.dropFirst(deleted)), trashed)
    }

    @Test("the first launch after the update indexes each active entry once with its whole text, then marks the library")
    func catchUpIndexesActiveEntriesOnce() async throws {
        let longText = String(repeating: "deep inside a long transcript ", count: 40)
        let seeded = try await seedLibrary(texts: ["trashed words", longText, "short note", "another note"], deleting: 1)
        let marker = LibraryStore.extraIndexerPassMarkerURL(in: seeded.url)
        #expect(!FileManager.default.fileExists(atPath: marker.path))

        let indexer = RecordingIndexer()
        let store = LibraryStore(libraryURL: seeded.url, extraIndexer: indexer)
        await store.catchUpExtraIndexer()
        await store.waitForExtraIndexer()

        let indexed = await indexer.indexed
        #expect(indexed.sorted() == seeded.active.map(\.id).sorted(), "each active entry once, none of the deleted ones")
        let texts = await indexer.texts
        let longEntry = try #require(seeded.active.first)
        #expect(texts[longEntry.id] == longText.trimmingCharacters(in: .whitespaces))
        #expect(FileManager.default.fileExists(atPath: marker.path))

        let reopenedIndexer = RecordingIndexer()
        let reopened = LibraryStore(libraryURL: seeded.url, extraIndexer: reopenedIndexer)
        await reopened.catchUpExtraIndexer()
        await reopened.waitForExtraIndexer()
        #expect(await reopenedIndexer.indexed.isEmpty, "a library with the marker is left alone")
    }

    @Test("only the library's owner runs the pass")
    func readerLeavesSpotlightAlone() async throws {
        let seeded = try await seedLibrary(texts: ["one", "two"])
        let indexer = RecordingIndexer()
        let reader = LibraryStore(libraryURL: seeded.url, extraIndexer: indexer, role: .reader)
        await reader.catchUpExtraIndexer()
        await reader.waitForExtraIndexer()

        #expect(await indexer.indexed.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: LibraryStore.extraIndexerPassMarkerURL(in: seeded.url).path))
    }
}
