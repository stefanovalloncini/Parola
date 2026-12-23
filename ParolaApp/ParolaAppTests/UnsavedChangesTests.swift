import Foundation
import Testing
@testable import Parola
import ParolaCore
import ParolaTestSupport

@MainActor
@Suite("Changes the library can't take", .serialized)
struct UnsavedChangesTests {
    private func openModel() async throws -> (AppModel, LibraryEntry) {
        let model = AppModel(bootstrap: AppBootstrap(
            mode: .test, library: makeTempLibraryURL("unsaved"), defaultsOverride: temporaryDefaults(), sideEffects: [],
            filePicker: TestFilePicker(), enabledFeaturesOverride: Set(ParolaFeature.allCases)
        ))
        let words = Transcript(
            segments: [TranscriptSegment(id: 0, start: 0, end: 2, text: "we ship on Friday")], language: "en", modelName: "stub"
        )
        let entry = try await model.library.add(transcript: words, audioSource: nil, category: .transcription)
        await model.refreshLibraryAndWait()
        _ = try await model.openEntry(entry.id)
        return (model, entry)
    }

    private func lock(_ entry: LibraryEntry, _ locked: Bool) throws {
        try FileManager.default.setAttributes([.posixPermissions: locked ? 0o555 : 0o755], ofItemAtPath: entry.bundleURL.path)
    }

    @Test("words that couldn't be saved say so after their transcript is left, and Retry saves them")
    func leftEditIsSaidAndSavedAgain() async throws {
        let (model, entry) = try await openModel()
        defer { try? lock(entry, false) }
        try lock(entry, true)
        model.editSegment(id: 0, newText: "we ship on Monday")
        #expect(await model.flushPendingTranscriptSave() == false)
        model.clearLoadedEntry()

        let notice = try #require(model.exportNotice)
        #expect(notice.tone == .failure)
        #expect(notice.unsavedEntryID == entry.id)
        let retry = try #require(notice.actions.first)

        try lock(entry, false)
        model.performNoticeAction(retry)
        let saved = await waitUntil {
            (try? await model.library.load(entry.id))?.document.transcript.text == "we ship on Monday"
        }
        #expect(saved)
        #expect(model.exportNotice == nil)
    }

    @Test("a split that couldn't be saved says so with its stars, and Retry shows it in the transcript opened again meanwhile")
    func splitIsSavedAgainWithItsStars() async throws {
        let (model, entry) = try await openModel()
        defer { try? lock(entry, false) }
        try await model.library.setSegmentFavorite(true, segmentID: 0, for: entry.id)
        await model.refreshLibraryAndWait()
        _ = try await model.openEntry(entry.id)
        try lock(entry, true)
        model.splitSegment(id: 0, atFraction: 0.5)
        let halves = try #require(model.transcript?.segments)
        let stars = model.favoriteSegmentIDs
        #expect(await model.flushPendingTranscriptSave() == false)
        model.clearLoadedEntry()
        let retry = try #require(model.exportNotice?.actions.first)
        #expect(model.nonFatalWarning == nil)

        try lock(entry, false)
        _ = try await model.openEntry(entry.id)
        #expect(model.transcript?.segments.count == 1)
        model.performNoticeAction(retry)
        let shown = await waitUntil { model.transcript?.segments.map(\.text) == halves.map(\.text) }
        #expect(shown)
        let stored = try await model.library.load(entry.id)
        #expect(stored.document.transcript.segments.map(\.id) == halves.map(\.id))
        #expect(Set(stored.entry.favoriteSegments) == stars)
    }

    @Test("a summary the library couldn't take says so")
    func unsavedSummaryIsSaid() async throws {
        let (model, entry) = try await openModel()
        defer { try? lock(entry, false) }
        model.summariseOperation = { _, _ in Summary(text: "recap") }
        try lock(entry, true)

        model.summariseTranscript()

        let said = await waitUntil { model.exportNotice?.unsavedEntryID == entry.id }
        #expect(said)
        #expect(model.transcript?.summary?.text == "recap")
    }
}
