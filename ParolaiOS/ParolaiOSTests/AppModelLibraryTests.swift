import Foundation
import os
import Testing
@testable import Parola
import ParolaCore

@Suite("AppModel library")
@MainActor
struct AppModelLibraryTests {
    private func makeModel() throws -> (AppModel, URL) {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("parola-appmodel-lib-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        return (AppModel(libraryURL: tmp, defaults: temporaryDefaults()), tmp)
    }

    private func transcript(_ text: String) -> Transcript {
        Transcript(
            segments: [TranscriptSegment(id: 0, start: 0, end: 1, text: text)],
            language: "en",
            modelName: "openai_whisper-tiny"
        )
    }

    @Test("Share gives the transcript's text, the audio when nothing was transcribed, and is hidden with neither")
    func shareFallsBackToAudio() async throws {
        let (model, tmp) = try makeModel()
        let audio = tmp.appendingPathComponent("memo.wav")
        try Data("audio".utf8).write(to: audio)
        let empty = Transcript(segments: [], language: "", modelName: "")

        let spoken = try await model.library.add(transcript: transcript("hello there"), audioSource: audio)
        let memo = try await model.library.add(transcript: empty, audioSource: audio)
        let blank = try await model.library.add(transcript: empty, audioSource: nil)

        guard case .text(let text) = await model.shareItem(for: spoken.id) else {
            Issue.record("expected the transcript's text")
            return
        }
        #expect(text.contains("hello there"))
        let shared = await model.shareItem(for: memo.id)
        guard case .audio(let url) = shared else {
            Issue.record("expected the memo's audio, got \(String(describing: shared))")
            return
        }
        #expect(FileManager.default.fileExists(atPath: url.path))
        #expect(url.path.hasPrefix(memo.bundleURL.path))
        #expect(AppModel.offersShare(memo))
        #expect(await model.shareItem(for: blank.id) == nil)
        #expect(!AppModel.offersShare(blank))
    }

    @Test("The label filter goes with the last transcript that has the label", .timeLimit(.minutes(1)))
    func labelFilterClears() async throws {
        let (model, _) = try makeModel()
        let entry = try await model.library.add(transcript: transcript("hello"), audioSource: nil)
        _ = try await model.library.add(transcript: transcript("other"), audioSource: nil)
        try await model.library.setLabels(["Work"], for: entry.id)
        model.refreshLibrary()
        try await pollUntil { model.labels.known == ["Work"] }
        model.labels.filter = "Work"

        model.deleteEntry(entry.id)
        try await pollUntil { model.libraryEntries.count == 1 }

        #expect(model.labels.filter == nil)
    }

    @Test("Open Last Transcript answers from the app's own store and leaves it pending for RootView")
    func openLatestUsesTheAppStore() async throws {
        defer {
            IntentPerformers.openLatest = nil
            IntentPerformers.library.withLock { $0 = nil }
        }
        let (model, _) = try makeModel()
        let older = try await model.library.add(transcript: transcript("older words"), audioSource: nil)
        try ParolaDocument.updateManifest(at: older.bundleURL) { $0.createdAt = Date(timeIntervalSinceNow: -3600) }
        let newest = try await model.library.add(transcript: transcript("newest words"), audioSource: nil)
        model.registerIntentPerformers()

        let perform = try #require(IntentPerformers.openLatest)
        let text = try await perform()

        #expect(text == "newest words")
        #expect(model.pendingOpenEntryID == newest.id)
    }

    @Test("an empty query clears the search results synchronously")
    func emptyQueryClears() throws {
        let (model, _) = try makeModel()
        model.searchScores = [:]
        model.search("")
        #expect(model.searchResults == nil)
    }

    @Test("a whitespace-only query is treated as empty")
    func whitespaceQueryClears() throws {
        let (model, _) = try makeModel()
        model.searchScores = [:]
        model.search("   ")
        #expect(model.searchResults == nil)
    }

    @Test("refreshLibrary publishes active and deleted entries")
    func refreshPublishesEntries() async throws {
        let (model, _) = try makeModel()
        let kept = try await model.library.add(transcript: transcript("kept"), audioSource: nil)
        let trashed = try await model.library.add(transcript: transcript("trashed"), audioSource: nil)
        try await model.library.delete(trashed.id)

        model.refreshLibrary()

        try await pollUntil {
            model.libraryEntries.map(\.id) == [kept.id]
                && model.deletedEntries.map(\.id) == [trashed.id]
        }
        #expect(model.libraryEntries.map(\.id) == [kept.id])
        #expect(model.deletedEntries.map(\.id) == [trashed.id])
    }

    @Test("search ranks matching entries and ignores non-matching ones")
    func searchFindsMatches() async throws {
        let (model, _) = try makeModel()
        let hit = try await model.library.add(
            transcript: transcript("the quick brown fox jumps"),
            audioSource: nil
        )
        _ = try await model.library.add(transcript: transcript("unrelated content here"), audioSource: nil)

        model.search("quick")

        try await pollUntil { model.searchResults?.map(\.id) == [hit.id] }
        let results = try #require(model.searchResults)
        #expect(results.map(\.id) == [hit.id])
    }

    @Test("deleteEntry moves an entry from the active list into the deleted list")
    func deleteMovesToTrash() async throws {
        let (model, _) = try makeModel()
        let kept = try await model.library.add(transcript: transcript("kept"), audioSource: nil)
        let target = try await model.library.add(transcript: transcript("doomed"), audioSource: nil)

        model.deleteEntry(target.id)

        try await pollUntil {
            model.libraryEntries.map(\.id) == [kept.id]
                && model.deletedEntries.map(\.id) == [target.id]
        }
        #expect(model.libraryEntries.map(\.id) == [kept.id])
        #expect(model.deletedEntries.map(\.id) == [target.id])
    }

    @Test("restoreEntry returns a soft-deleted entry to the active list")
    func restoreReturnsToActive() async throws {
        let (model, _) = try makeModel()
        let target = try await model.library.add(transcript: transcript("comeback"), audioSource: nil)
        try await model.library.delete(target.id)

        model.restoreEntry(target.id)

        try await pollUntil {
            model.libraryEntries.map(\.id) == [target.id]
                && model.deletedEntries.isEmpty
        }
        #expect(model.libraryEntries.map(\.id) == [target.id])
        #expect(model.deletedEntries.isEmpty)
    }

    @Test("purgeDeleted permanently removes a soft-deleted entry")
    func purgeRemovesPermanently() async throws {
        let (model, _) = try makeModel()
        let target = try await model.library.add(transcript: transcript("gone"), audioSource: nil)
        model.deleteEntry(target.id)
        try await pollUntil { model.deletedEntries.map(\.id) == [target.id] }

        model.purgeDeleted([target.id])
        try await pollUntil { model.libraryEntries.isEmpty && model.deletedEntries.isEmpty }

        #expect(model.libraryEntries.isEmpty)
        #expect(model.deletedEntries.isEmpty)
        let stillOnDisk = FileManager.default.fileExists(atPath: target.bundleURL.path)
        #expect(stillOnDisk == false)
    }

    @Test("a purge leaves an entry recovered since the list was drawn, and takes it once it is deleted again")
    func deleteRestorePurgeLifecycle() async throws {
        let (model, _) = try makeModel()
        let target = try await model.library.add(transcript: transcript("lifecycle"), audioSource: nil)

        model.deleteEntry(target.id)
        try await pollUntil { model.deletedEntries.map(\.id) == [target.id] }

        model.restoreEntry(target.id)
        try await pollUntil { model.libraryEntries.map(\.id) == [target.id] }

        await model.purgeDeleted([target.id]).value
        #expect(FileManager.default.fileExists(atPath: target.bundleURL.path))
        #expect(model.lastError == nil)

        model.deleteEntry(target.id)
        try await pollUntil { model.deletedEntries.map(\.id) == [target.id] }
        model.purgeDeleted([target.id])
        try await pollUntil { model.libraryEntries.isEmpty && model.deletedEntries.isEmpty }

        #expect(model.libraryEntries.isEmpty)
        #expect(model.deletedEntries.isEmpty)
    }
}
