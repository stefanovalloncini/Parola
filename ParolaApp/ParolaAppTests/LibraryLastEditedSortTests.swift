import Foundation
import Testing
@testable import Parola
import ParolaCore
import ParolaTestSupport

@MainActor
@Suite("Library Last Edited sort")
struct LibraryLastEditedSortTests {
    private static let baseDate = Date(timeIntervalSince1970: 1_700_000_000)

    private static func entry(_ id: String, created: TimeInterval, edited: TimeInterval? = nil) -> LibraryEntry {
        let manifest = ParolaDocument.Manifest(
            createdAt: baseDate.addingTimeInterval(created),
            originalAudioName: "\(id).m4a",
            modelName: "stub",
            language: "en",
            updatedAt: edited.map { baseDate.addingTimeInterval($0) }
        )
        return LibraryEntry(id: id, bundleURL: URL(fileURLWithPath: "/tmp/LibraryLastEditedSortTests/\(id).parola"), manifest: manifest)
    }

    private func makeModel() -> AppModel {
        AppModel(skipBootstrap: true, defaults: temporaryDefaults(), libraryURL: makeTempLibraryURL("last-edited"))
    }

    @Test("Last Edited puts the latest edit first and counts an entry never edited from when it was made")
    func ordersByLastEdit() throws {
        let model = makeModel()
        model.librarySortOrder = try #require(LibrarySortOrder(rawValue: "lastEdited"))

        let sorted = model.sortedLibraryEntries([
            Self.entry("early-edit", created: 100, edited: 200),
            Self.entry("never-edited", created: 300),
            Self.entry("late-edit", created: 0, edited: 500),
        ])

        #expect(sorted.map(\.id) == ["late-edit", "never-edited", "early-edit"])
    }

    @Test("a saved edit moves its entry to the top of a list sorted by Last Edited")
    func savedEditMovesTheEntryUp() async throws {
        let model = makeModel()
        let seedStore = LibraryStore(libraryURL: model.library.libraryURL, extraIndexer: nil)
        func seed(_ text: String, age: TimeInterval) async throws -> LibraryEntry {
            let entry = try await seedStore.add(
                transcript: Transcript(segments: [TranscriptSegment(id: 0, start: 0, end: 1, text: text)], language: "en", modelName: "stub"),
                audioSource: nil
            )
            try ParolaDocument.updateManifest(at: entry.bundleURL) { $0.createdAt = Date(timeIntervalSinceNow: -age) }
            return entry
        }
        let older = try await seed("older", age: 7_200)
        let newer = try await seed("newer", age: 3_600)
        model.librarySortOrder = try #require(LibrarySortOrder(rawValue: "lastEdited"))
        await model.library.dropCaches()
        await model.refreshLibraryAndWait()
        #expect(model.libraryEntries.map(\.id) == [newer.id, older.id])

        model.selectedEntryID = older.id
        model.transcript = Transcript(segments: [TranscriptSegment(id: 0, start: 0, end: 1, text: "older")], language: "en", modelName: "stub")
        model.editSegment(id: 0, newText: "older, edited")
        await model.flushPendingTranscriptSave()

        let moved = await waitUntil(timeoutMs: 3_000) { model.libraryEntries.first?.id == older.id }
        #expect(moved)
    }
}
