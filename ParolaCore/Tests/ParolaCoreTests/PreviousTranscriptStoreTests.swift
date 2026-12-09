import Foundation
import Testing
@testable import ParolaCore

@Suite("Previous transcript store", .tags(.fileSystem))
struct PreviousTranscriptStoreTests {
    private let created = Date(timeIntervalSince1970: 1_800_000_000)
    private let rerun = Date(timeIntervalSince1970: 1_800_086_400)

    private func makeLibrary() throws -> LibraryStore {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("parola-previous-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return LibraryStore(libraryURL: folder, extraIndexer: nil)
    }

    private func audio() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("parola-previous-\(UUID().uuidString).wav")
        try Data("RIFFfakeaudio".utf8).write(to: url)
        return url
    }

    private func transcript(_ text: String, model: String, language: String = "en") -> Transcript {
        Transcript(segments: [TranscriptSegment(id: 0, start: 0, end: 2, text: text, speaker: "Speaker 1")], language: language, modelName: model)
    }

    /// An entry first transcribed with `tiny`, its text edited by hand, with a summary and a chat that Transcribe Again removes.
    private func seed(_ library: LibraryStore) async throws -> LibraryEntry {
        let source = try audio()
        defer { try? FileManager.default.removeItem(at: source) }
        var first = transcript("the first take", model: "tiny")
        first.summary = Summary(text: "recap")
        first.chatHistory = [ChatMessage(role: .user, text: "what was said?")]
        let entry = try await library.add(transcript: first, audioSource: source)
        try ParolaDocument.updateManifest(at: entry.bundleURL) { $0.createdAt = created }
        try await library.mutateTranscript(for: entry.id) { $0.segments[0].text = "the first take, edited" }
        return entry
    }

    @Test("Transcribe Again keeps the transcript it replaces, hand edits included, with its model, language and date")
    func keepsWhatItReplaces() async throws {
        let library = try makeLibrary()
        let entry = try await seed(library)

        try await library.replaceTranscriptKeepingPrevious(transcript("the second take", model: "large", language: "it"), for: entry.id, transcribedAt: rerun)

        let loaded = try await library.load(entry.id)
        #expect(loaded.document.transcript.segments.map(\.text) == ["the second take"])
        #expect(loaded.entry.transcribedAt == rerun)
        #expect(loaded.entry.previousTranscript == PreviousTranscriptStamp(modelName: "tiny", language: "en", transcribedAt: created))
        let kept = try #require(try await library.previousTranscript(of: entry.id))
        #expect(kept.segments.map(\.text) == ["the first take, edited"])
        #expect(kept.segments.map(\.speaker) == ["Speaker 1"])
        #expect(kept.summary == nil)
        #expect(kept.chatHistory == nil)
    }

    @Test("only the last transcript replaced is kept, and one with no words isn't")
    func keepsOnlyTheLast() async throws {
        let library = try makeLibrary()
        let entry = try await seed(library)
        try await library.replaceTranscriptKeepingPrevious(transcript("the second take", model: "small"), for: entry.id, transcribedAt: rerun)
        try await library.replaceTranscriptKeepingPrevious(transcript("the third take", model: "large"), for: entry.id, transcribedAt: rerun + 60)

        #expect(try await library.previousTranscript(of: entry.id)?.segments.map(\.text) == ["the second take"])
        #expect(try await library.load(entry.id).entry.previousTranscript?.modelName == "small")
        #expect(try await library.load(entry.id).entry.previousTranscript?.transcribedAt == rerun)

        try await library.updateTranscript(Transcript(segments: [], language: "en", modelName: "large"), for: entry.id)
        try await library.replaceTranscriptKeepingPrevious(transcript("the fourth take", model: "large"), for: entry.id)
        #expect(try await library.load(entry.id).entry.previousTranscript == nil)
        #expect(try await library.previousTranscript(of: entry.id) == nil)
        #expect(!FileManager.default.fileExists(atPath: PreviousTranscriptFile.url(in: entry.bundleURL).path))
    }

    @Test("restoring puts the kept transcript back with its model, language and date, stops keeping it and hands back the other")
    func restore() async throws {
        let library = try makeLibrary()
        let entry = try await seed(library)
        try await library.replaceTranscriptKeepingPrevious(transcript("the second take", model: "large", language: "it"), for: entry.id, transcribedAt: rerun)

        let swap = try #require(try await library.restorePreviousTranscript(of: entry.id))

        #expect(swap.replaced.segments.map(\.text) == ["the second take"])
        #expect(swap.transcribedAt == rerun)
        let loaded = try await library.load(entry.id)
        #expect(loaded.document.transcript.segments.map(\.text) == ["the first take, edited"])
        #expect(loaded.entry.modelName == "tiny")
        #expect(loaded.entry.language == "en")
        #expect(loaded.entry.transcribedAt == created)
        #expect(loaded.entry.previousTranscript == nil)
        #expect(!FileManager.default.fileExists(atPath: PreviousTranscriptFile.url(in: entry.bundleURL).path))
        #expect(try await library.restorePreviousTranscript(of: entry.id) == nil)

        try await library.replaceTranscriptKeepingPrevious(swap.replaced, for: entry.id, transcribedAt: swap.transcribedAt)
        let undone = try await library.load(entry.id)
        #expect(undone.document.transcript.segments.map(\.text) == ["the second take"])
        #expect(undone.entry.previousTranscript == PreviousTranscriptStamp(modelName: "tiny", language: "en", transcribedAt: created))
    }

    @Test("discarding stops keeping it and hands it back, and keeping it again brings it back as it was")
    func discardAndKeepAgain() async throws {
        let library = try makeLibrary()
        let entry = try await seed(library)
        try await library.replaceTranscriptKeepingPrevious(transcript("the second take", model: "large"), for: entry.id, transcribedAt: rerun)

        let dropped = try #require(try await library.discardPreviousTranscript(of: entry.id))

        #expect(dropped.transcript.segments.map(\.text) == ["the first take, edited"])
        #expect(try await library.load(entry.id).entry.previousTranscript == nil)
        #expect(try await library.load(entry.id).document.transcript.segments.map(\.text) == ["the second take"])
        #expect(!FileManager.default.fileExists(atPath: PreviousTranscriptFile.url(in: entry.bundleURL).path))

        try await library.keepPreviousTranscript(dropped.transcript, stamp: dropped.stamp, for: entry.id)
        #expect(try await library.previousTranscript(of: entry.id)?.segments.map(\.text) == ["the first take, edited"])
        #expect(try await library.load(entry.id).entry.previousTranscript == dropped.stamp)
    }

    @Test("it stays through Recently Deleted and a deleted audio, and goes with the entry")
    func lifecycle() async throws {
        let library = try makeLibrary()
        let entry = try await seed(library)
        try await library.replaceTranscriptKeepingPrevious(transcript("the second take", model: "large"), for: entry.id, transcribedAt: rerun)

        try await library.delete(entry.id)
        try await library.restore(entry.id)
        #expect(try await library.previousTranscript(of: entry.id)?.segments.map(\.text) == ["the first take, edited"])

        try await library.deleteAudio(of: entry.id)
        #expect(try await library.load(entry.id).document.audioURL == nil)
        #expect(try await library.previousTranscript(of: entry.id)?.segments.map(\.text) == ["the first take, edited"])

        try await library.delete(entry.id)
        try await library.purge(entry.id)
        #expect(!FileManager.default.fileExists(atPath: entry.bundleURL.path))
    }
}
