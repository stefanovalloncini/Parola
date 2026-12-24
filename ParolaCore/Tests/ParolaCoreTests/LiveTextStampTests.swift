import Foundation
import Testing
@testable import ParolaCore

@Suite("Live text mark", .tags(.fileSystem))
struct LiveTextStampTests {
    private func makeFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("parola-live-text-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    private func transcript(_ texts: [String], model: String = "live") -> Transcript {
        Transcript(
            segments: texts.enumerated().map { index, text in
                TranscriptSegment(
                    id: index, start: Double(index) + 0.1, end: Double(index) + 0.7, text: text, speaker: "Speaker \(index + 1)",
                    words: [WordTiming(id: "\(index)-0", word: text, start: Double(index) + 0.1, end: Double(index) + 0.7, probability: 0.3)]
                )
            },
            language: "it", modelName: model
        )
    }

    private func landed(in library: LibraryStore) async throws -> LibraryEntry.ID {
        let entry = try await library.add(transcript: transcript(["perché no", "sì"]), audioSource: nil, isLiveText: true)
        try await library.mutateSpeakerAssignments(for: entry.id) { $0["Speaker 1"] = UUID() }
        try await library.stampLiveText(of: entry.id, landed: library.edits(of: entry.id))
        return entry.id
    }

    @Test("live text nobody changed is known as untouched at the next launch, and any change to it shows")
    func changesShow() async throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let id = try await landed(in: LibraryStore(libraryURL: folder, extraIndexer: nil))
        let library = LibraryStore(libraryURL: folder, extraIndexer: nil)

        #expect(try await library.load(id).entry.holdsLiveText)
        let held = try await library.edits(of: id)
        #expect(try await library.untouchedLiveText(of: id) == held)

        try await library.setFavoriteSegments([1], for: id)
        #expect(try await library.untouchedLiveText(of: id) == nil, "a star")
        try await library.setFavoriteSegments([], for: id)
        try await library.setSegmentNote("ask again", segmentID: 0, for: id)
        #expect(try await library.untouchedLiveText(of: id) == nil, "a note")
        try await library.setSegmentNote(nil, segmentID: 0, for: id)
        #expect(try await library.untouchedLiveText(of: id) != nil, "taken back")
        let translation = TranscriptTranslation(targetLanguage: "en", segments: [0: "why not"], createdAt: Date(), provider: "test")
        try await library.mutateTranscript(for: id) { $0.translation = translation }
        #expect(try await library.untouchedLiveText(of: id) == nil, "a translation")
        #expect(try await library.replaceTranscript(of: id, with: transcript(["full"]), ifStill: held, carryingWork: true) == false)
        try await library.mutateTranscript(for: id) { $0.translation = nil }
        try await library.mutateTranscript(for: id) { $0.segments[0].text = "perché sì" }
        #expect(try await library.untouchedLiveText(of: id) == nil, "an edit")
        #expect(try await library.load(id).entry.holdsLiveText, "edited live text is still live text")
    }

    @Test("the mark goes with the live text and comes back with it, never as untouched")
    func followsTheText() async throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let library = LibraryStore(libraryURL: folder, extraIndexer: nil)
        let id = try await landed(in: library)

        try await library.replaceTranscriptKeepingPrevious(transcript(["perché no, sì"], model: "full"), for: id)
        #expect(try await library.load(id).entry.holdsLiveText == false)

        try await library.restorePreviousTranscript(of: id)
        #expect(try await library.load(id).entry.holdsLiveText)
        #expect(try await library.untouchedLiveText(of: id) == nil, "put back by hand")

        let expected = try await library.edits(of: id)
        #expect(try await library.replaceTranscript(of: id, with: transcript(["tutto"], model: "full"), ifStill: expected, carryingWork: true))
        #expect(try await library.load(id).entry.holdsLiveText == false, "gone with the words, before anything else is written")
    }

    @Test("an entry that never held live text is never marked")
    func othersStayUnmarked() async throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let library = LibraryStore(libraryURL: folder, extraIndexer: nil)
        let entry = try await library.add(transcript: transcript(["a full run"], model: "full"), audioSource: nil)

        try await library.stampLiveText(of: entry.id, landed: library.edits(of: entry.id))

        #expect(try await library.load(entry.id).entry.holdsLiveText == false)
        #expect(try await library.untouchedLiveText(of: entry.id) == nil)
    }
}
