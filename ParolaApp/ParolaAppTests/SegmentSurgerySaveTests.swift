import Foundation
import Testing
import ParolaCore
@testable import Parola
import ParolaTestSupport

@MainActor
@Suite("Segment surgery saves in one write", .serialized)
struct SegmentSurgerySaveTests {
    enum Surgery: CaseIterable {
        case split, merge, delete
    }

    private func loadedModel() async throws -> (AppModel, LibraryEntry) {
        let model = AppModel(
            skipBootstrap: true,
            defaults: temporaryDefaults(),
            libraryURL: makeTempLibraryURL("surgery-save")
        )
        let seedStore = LibraryStore(libraryURL: model.library.libraryURL, extraIndexer: nil)
        let seeded = try await seedStore.add(
            transcript: Transcript(
                segments: [
                    TranscriptSegment(id: 0, start: 0, end: 2, text: "hello world"),
                    TranscriptSegment(id: 1, start: 2, end: 4, text: "second segment here"),
                    TranscriptSegment(id: 2, start: 4, end: 6, text: "third"),
                ],
                language: "en",
                modelName: "stub"
            ),
            audioSource: nil,
            category: .transcription
        )
        try await seedStore.setFavoriteSegments([1], for: seeded.id)
        try await seedStore.setSegmentNote("a note", segmentID: 1, for: seeded.id)
        await model.library.dropCaches()
        model.loadEntry(seeded.id)
        let opened = await waitUntil { model.selectedEntryID == seeded.id && model.transcript != nil }
        #expect(opened)
        let stamped = await waitUntil { model.libraryEntry(id: seeded.id)?.lastOpenedAt != nil }
        #expect(stamped)
        await model.libraryRefreshTask?.value
        #expect(model.favoriteSegmentIDs == [1])
        #expect(model.segmentNotesByID == [1: "a note"])
        return (model, seeded)
    }

    private struct Disk {
        let ids: [Int]
        let favorites: [Int]
        let notes: [Int: String]
    }

    private func onDisk(_ entry: LibraryEntry) throws -> Disk {
        let document = try ParolaDocument.read(at: entry.bundleURL)
        let notes = Dictionary(
            uniqueKeysWithValues: document.manifest.segmentNotes.compactMap { key, value in Int(key).map { ($0, value) } }
        )
        return Disk(
            ids: document.transcript.segments.map(\.id),
            favorites: document.manifest.favoriteSegments.sorted(),
            notes: notes
        )
    }

    @Test("a split, a merge and a delete of a starred, noted segment leave the bundle's stars and notes on ids its transcript has", arguments: Surgery.allCases)
    func surgeryLeavesTheBundleAgreeing(_ surgery: Surgery) async throws {
        let (model, entry) = try await loadedModel()

        switch surgery {
        case .split: model.splitSegment(id: 1, atFraction: 0.5)
        case .merge: model.mergeSegmentWithNext(id: 1)
        case .delete: model.deleteSegment(id: 1)
        }
        await model.flushPendingTranscriptSave()

        let disk = try onDisk(entry)
        switch surgery {
        case .split:
            #expect(disk.ids == [0, 3, 4, 2])
            #expect(disk.favorites == [3])
            #expect(disk.notes == [3: "a note"])
        case .merge:
            #expect(disk.ids == [0, 1])
            #expect(disk.favorites == [1])
            #expect(disk.notes == [1: "a note"])
        case .delete:
            #expect(disk.ids == [0, 2])
            #expect(disk.favorites.isEmpty)
            #expect(disk.notes.isEmpty)
        }
    }

    @Test("undoing a surgery leaves the bundle's stars and notes on ids its transcript has")
    func undoLeavesTheBundleAgreeing() async throws {
        let (model, entry) = try await loadedModel()
        let undo = UndoManager()
        undo.groupsByEvent = false
        model.undoManager = undo

        model.deleteSegment(id: 1)
        await model.flushPendingTranscriptSave()
        #expect(try onDisk(entry).favorites.isEmpty)

        undo.undo()
        await model.flushPendingTranscriptSave()

        let disk = try onDisk(entry)
        #expect(disk.ids == [0, 1, 2])
        #expect(disk.favorites == [1])
        #expect(disk.notes == [1: "a note"])
    }

    @Test("the quit's drain, straight after a split, hands back the remapped stars and notes with the transcript")
    func drainCarriesTheMaps() async throws {
        let (model, entry) = try await loadedModel()

        model.splitSegment(id: 1, atFraction: 0.5)
        let pending = try #require(model.cancelAndDrainPendingTranscriptSave())

        let firstHalf = pending.transcript.segments[1].id
        #expect(pending.id == entry.id)
        #expect(pending.favorites == [firstHalf])
        #expect(pending.notes == [firstHalf: "a note"])

        try await model.library.updateTranscript(
            pending.transcript, for: pending.id, favorites: pending.favorites, notes: pending.notes
        )
        let disk = try onDisk(entry)
        #expect(disk.favorites == [firstHalf])
        #expect(disk.notes == [firstHalf: "a note"])
    }

    @Test("a save that starts after the maps landed carries none, so a star set in between survives it")
    func laterSavesLeaveNewStarsAlone() async throws {
        let (model, entry) = try await loadedModel()

        model.splitSegment(id: 1, atFraction: 0.5)
        await model.flushPendingTranscriptSave()
        #expect(model.pendingSaveMaps == nil)

        _ = try await model.setSegmentFavorite(2, isFavorite: true)
        model.editSegment(id: 2, newText: "third, edited")
        await model.flushPendingTranscriptSave()

        let disk = try onDisk(entry)
        #expect(disk.favorites.contains(2))
        #expect(disk.ids.contains(2))
    }
}
