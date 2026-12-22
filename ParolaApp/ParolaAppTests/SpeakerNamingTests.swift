import Foundation
import Testing
@testable import Parola
import ParolaCore
import ParolaTestSupport

@MainActor
@Suite("Naming one turn, and merging speakers")
struct SpeakerNamingTests {
    /// Ann speaks in lines 0–1 and again in 3–4, Bo between them.
    private static func transcript() -> Transcript {
        func line(_ id: Int, _ speaker: String) -> TranscriptSegment {
            let start = Double(id * 2)
            return TranscriptSegment(
                id: id, start: start, end: start + 2, text: "line \(id)", speaker: speaker,
                words: [WordTiming(id: "\(id)-0", word: "line \(id)", start: start, end: start + 2, probability: 1, speaker: speaker)]
            )
        }
        var transcript = Transcript(
            segments: [line(0, "Ann"), line(1, "Ann"), line(2, "Bo"), line(3, "Ann"), line(4, "Ann")], language: "en", modelName: "stub"
        )
        transcript.summary = Summary(text: "Ann and Bo talk.")
        transcript.chatHistory = [ChatMessage(role: .user, text: "Who is Ann?")]
        return transcript
    }

    private func openModel(_ label: String) async throws -> (AppModel, UndoManager) {
        let model = PeopleTestSupport.makeModel(label)
        let store = LibraryStore(libraryURL: model.library.libraryURL, extraIndexer: nil)
        let entry = try await store.add(transcript: Self.transcript(), audioSource: nil, category: .transcription)
        try await store.setSegmentNote("check this", segmentID: 3, for: entry.id)
        try await store.setSegmentFavorite(true, segmentID: 4, for: entry.id)
        _ = try await store.setFlags([EntryFlag(time: 7)], for: entry.id)
        await model.library.dropCaches()
        await model.refreshLibraryAndWait()
        try await PeopleTestSupport.open(model, entry: entry)
        let undo = UndoManager()
        undo.groupsByEvent = false
        model.undoManager = undo
        return (model, undo)
    }

    private func person(_ name: String, in model: AppModel) async throws -> Person {
        await model.peopleController.addPerson(named: name)
        return try #require(model.peopleController.person(named: name))
    }

    @Test("This turn only names that turn's lines and leaves the rest of the entry alone, and one undo puts it back")
    func oneTurn() async throws {
        let (model, undo) = try await openModel("naming-turn")
        let people = model.peopleController
        let ann = try await person("Ann", in: model)
        let cy = try await person("Cy", in: model)
        await people.assignSpeaker(label: "Ann", to: ann)
        let before = try #require(model.transcript)
        #expect(people.speakerTurns(of: "Ann").count == 2)

        await people.assignSpeaker(label: "Ann", to: cy, turnAt: 4)

        var expected = before
        for index in [3, 4] {
            expected.segments[index].speaker = "Cy"
            expected.segments[index].words?[0].speaker = "Cy"
        }
        #expect(model.transcript == expected)
        #expect(people.speakerAssignments == ["Ann": ann.id, "Cy": cy.id])
        #expect(model.segmentNotesByID == [3: "check this"])
        #expect(model.favoriteSegmentIDs == [4])
        #expect(model.selectedEntryFlags.map(\.time) == [7])

        await people.assignSpeaker(label: "Ann", to: cy, turnAt: 2)
        #expect(model.transcript == expected, "line 2 is Bo's turn")

        undo.undo()
        #expect(model.transcript == before)
        #expect(people.speakerAssignments == ["Ann": ann.id])
    }

    @Test("a merged speaker ends up under the other's name and person, renamed after the merge or not, and one undo parts them", arguments: [nil, "Anna"])
    func mergeUndoes(_ renamed: String?) async throws {
        let (model, undo) = try await openModel("naming-merge-\(renamed ?? "kept")")
        let people = model.peopleController
        let ann = try await person("Ann", in: model)
        let bo = try await person("Bo", in: model)
        await people.assignSpeaker(label: "Ann", to: ann)
        await people.assignSpeaker(label: "Bo", to: bo)
        let before = try #require(model.transcript)

        var drafts = SpeakerNameDrafts()
        drafts.merge("Bo", into: "Ann")
        if let renamed { drafts.rename("Ann", to: renamed) }
        people.applySpeakerRenames(drafts.renames, merging: drafts.merged)

        let name = renamed ?? "Ann"
        #expect(model.transcript?.uniqueSpeakers == [name])
        #expect(people.speakerAssignments == [name: ann.id])

        undo.undo()
        #expect(model.transcript == before)
        #expect(people.speakerAssignments == ["Ann": ann.id, "Bo": bo.id])
    }
}
