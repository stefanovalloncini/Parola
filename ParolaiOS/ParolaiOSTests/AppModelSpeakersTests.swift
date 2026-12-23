import Foundation
import Testing
@testable import Parola
import ParolaCore

@Suite("AppModel speaker renames")
@MainActor
struct AppModelSpeakersTests {
    private func makeModel() throws -> (AppModel, URL) {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("parola-appmodel-speakers-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        return (AppModel(libraryURL: tmp, defaults: temporaryDefaults()), tmp)
    }

    private func twoSpeakerTranscript() -> Transcript {
        Transcript(
            segments: [
                TranscriptSegment(id: 0, start: 0, end: 1, text: "Hello", speaker: "SPEAKER_00"),
                TranscriptSegment(id: 1, start: 1, end: 2, text: "Hi there", speaker: "SPEAKER_01"),
                TranscriptSegment(id: 2, start: 2, end: 3, text: "How are you", speaker: "SPEAKER_00"),
            ],
            language: "en",
            modelName: "openai_whisper-tiny"
        )
    }

    @Test("rewrites every segment for the renamed speaker")
    func rewritesMatchingSegments() async throws {
        let (model, _) = try makeModel()
        let entry = try await model.library.add(transcript: twoSpeakerTranscript(), audioSource: nil)

        let updated = await model.applySpeakerRenames(
            ["SPEAKER_00": "Alice"],
            on: twoSpeakerTranscript(),
            entryID: entry.id
        )

        #expect(updated.segments[0].speaker == "Alice")
        #expect(updated.segments[2].speaker == "Alice")
        #expect(updated.segments[1].speaker == "SPEAKER_01")
    }

    @Test("a name typed in another casing takes the spelling of the person already stored")
    func existingPersonKeepsSpelling() async throws {
        let (model, _) = try makeModel()
        let entry = try await model.library.add(transcript: twoSpeakerTranscript(), audioSource: nil)
        _ = await model.peopleStore.recordUsage(name: "Alice")

        let updated = await model.applySpeakerRenames(
            ["SPEAKER_00": "alice"],
            on: twoSpeakerTranscript(),
            entryID: entry.id
        )

        #expect(updated.segments[0].speaker == "Alice")
        #expect(await model.peopleStore.people.map(\.name).filter { $0.lowercased() == "alice" } == ["Alice"])
    }

    @Test("swapping two speakers keeps them apart")
    func swapKeepsSpeakersApart() async throws {
        let (model, _) = try makeModel()
        let entry = try await model.library.add(transcript: twoSpeakerTranscript(), audioSource: nil)

        let updated = await model.applySpeakerRenames(
            ["SPEAKER_00": "SPEAKER_01", "SPEAKER_01": "SPEAKER_00"],
            on: twoSpeakerTranscript(),
            entryID: entry.id
        )

        #expect(updated.segments.map(\.speaker) == ["SPEAKER_01", "SPEAKER_00", "SPEAKER_01"])
        let stored = try await model.library.load(entry.id).document.transcript
        #expect(stored.segments.map(\.speaker) == ["SPEAKER_01", "SPEAKER_00", "SPEAKER_01"])
    }

    @Test("trims whitespace around the new name")
    func trimsName() async throws {
        let (model, _) = try makeModel()
        let entry = try await model.library.add(transcript: twoSpeakerTranscript(), audioSource: nil)

        let updated = await model.applySpeakerRenames(
            ["SPEAKER_01": "  Bob \n"],
            on: twoSpeakerTranscript(),
            entryID: entry.id
        )

        #expect(updated.segments[1].speaker == "Bob")
    }

    @Test("a blank replacement name leaves the speaker untouched")
    func skipsBlankNames() async throws {
        let (model, _) = try makeModel()
        let entry = try await model.library.add(transcript: twoSpeakerTranscript(), audioSource: nil)

        let updated = await model.applySpeakerRenames(
            ["SPEAKER_00": "   "],
            on: twoSpeakerTranscript(),
            entryID: entry.id
        )

        #expect(updated.segments[0].speaker == "SPEAKER_00")
        #expect(updated.segments[2].speaker == "SPEAKER_00")
    }

    @Test("a rename from a page's older copy keeps the summary and the chat saved since")
    func renameKeepsWhatWasSavedSince() async throws {
        let (model, _) = try makeModel()
        let entry = try await model.library.add(transcript: twoSpeakerTranscript(), audioSource: nil)
        try await model.library.setSummary(Summary(text: "the digest", chapters: []), for: entry.id)
        try await model.library.setChatHistory([ChatMessage(role: .user, text: "Who spoke?")], for: entry.id)

        let updated = await model.applySpeakerRenames(["SPEAKER_00": "Alice"], on: twoSpeakerTranscript(), entryID: entry.id)

        #expect(updated.summary?.text == "the digest")
        let stored = try await model.library.load(entry.id).document.transcript
        #expect(stored.summary?.text == "the digest")
        #expect(stored.chatHistory?.map(\.text) == ["Who spoke?"])
        #expect(stored.uniqueSpeakers.contains("Alice"))
    }

    @Test("the rename is persisted to the library bundle")
    func persistsRename() async throws {
        let (model, _) = try makeModel()
        let entry = try await model.library.add(transcript: twoSpeakerTranscript(), audioSource: nil)

        _ = await model.applySpeakerRenames(
            ["SPEAKER_00": "Alice", "SPEAKER_01": "Bob"],
            on: twoSpeakerTranscript(),
            entryID: entry.id
        )

        let loaded = try await model.library.load(entry.id)
        #expect(loaded.document.transcript.uniqueSpeakers.sorted() == ["Alice", "Bob"])
    }

    @Test("naming one turn leaves the speaker's other turns alone, and a line that changed since is not touched")
    func namesOneTurn() async throws {
        let (model, _) = try makeModel()
        let page = twoSpeakerTranscript()
        let entry = try await model.library.add(transcript: page, audioSource: nil)

        let named = await model.nameTurn(at: page.segments[2], "Alice", on: page, entryID: entry.id)
        #expect(named.segments.map(\.speaker) == ["SPEAKER_00", "SPEAKER_01", "Alice"])

        let again = await model.nameTurn(at: page.segments[2], "Bob", on: page, entryID: entry.id)
        #expect(again == page && model.lastError != nil)
        #expect(try await model.library.load(entry.id).document.transcript == named)
    }

    @Test("a speaker merged into one without a name makes no person of the label")
    func mergeMintsNobody() async throws {
        let (model, _) = try makeModel()
        let entry = try await model.library.add(transcript: twoSpeakerTranscript(), audioSource: nil)
        let before = await model.peopleStore.people.map(\.name)
        var drafts = SpeakerNameDrafts()
        drafts.merge("SPEAKER_01", into: "SPEAKER_00")

        let merged = await model.applySpeakerRenames(drafts.renames, on: twoSpeakerTranscript(), entryID: entry.id)

        #expect(merged.uniqueSpeakers == ["SPEAKER_00"])
        #expect(await model.peopleStore.people.map(\.name) == before)
    }
}
