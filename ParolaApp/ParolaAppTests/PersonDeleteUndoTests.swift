import Foundation
import Testing
@testable import Parola
import ParolaCore
import ParolaTestSupport

@MainActor
@Suite("Undo deleting a person", .serialized)
struct PersonDeleteUndoTests {
    private func undoManager(for model: AppModel) -> UndoManager {
        let undo = UndoManager()
        undo.groupsByEvent = false
        model.undoManager = undo
        return undo
    }

    @Test("deleting a person is one undo step: undo puts them back in the directory and in every entry's map, redo deletes again")
    func deleteUndoesAsOneStep() async throws {
        let model = PeopleTestSupport.makeModel("delete-undo")
        let first = try await PeopleTestSupport.seed(model, text: "first")
        let second = try await PeopleTestSupport.seed(model, text: "second")
        try await PeopleTestSupport.open(model, entry: second)
        await model.peopleController.assignSpeaker(label: "SPEAKER_00", toNewPersonNamed: "Ada")
        try await PeopleTestSupport.open(model, entry: first)
        await model.peopleController.assignSpeaker(label: "SPEAKER_00", toNewPersonNamed: "Ada")
        await model.peopleController.assignSpeaker(label: "SPEAKER_01", toNewPersonNamed: "Grace")
        let ada = try #require(model.peopleController.person(named: "Ada"))
        let grace = try #require(model.peopleController.person(named: "Grace"))
        let directory = model.peopleController.people
        let undo = undoManager(for: model)

        await model.peopleController.deletePerson(ada.id)
        #expect(undo.undoActionName == "Delete Person")
        #expect(model.peopleController.people.map(\.name) == ["Grace"])
        #expect(model.libraryEntry(id: first.id)?.speakerAssignments == ["Grace": grace.id])

        undo.undo()
        #expect(await waitUntil {
            model.peopleController.people == directory
                && model.libraryEntry(id: first.id)?.speakerAssignments == ["Ada": ada.id, "Grace": grace.id]
                && model.libraryEntry(id: second.id)?.speakerAssignments == ["Ada": ada.id]
        })
        await model.peopleController.personRenameTask?.value
        #expect(model.transcript?.segments.map(\.speaker) == ["Ada", "Grace", "Ada"])
        #expect(!undo.canUndo)

        undo.redo()
        #expect(undo.undoActionName == "Delete Person")
        #expect(await waitUntil {
            model.peopleController.people.map(\.name) == ["Grace"]
                && model.libraryEntry(id: second.id)?.speakerAssignments.isEmpty == true
        })
    }

    @Test("undo gives the person back their voice, and a voice that was turned off stays off")
    func undoBringsBackTheVoice() async throws {
        let (model, _) = VoiceTestSupport.makeModel("delete-undo-voice")
        let anna = try await VoiceTestSupport.person(model, "Anna", voice: 1)
        let bruno = try await VoiceTestSupport.person(model, "Bruno")
        await model.setVoiceRecognition(false, for: bruno.id)
        let undo = undoManager(for: model)

        await model.peopleController.deletePerson(anna.id)
        await model.peopleController.deletePerson(bruno.id)
        await model.awaitVoiceWork()
        #expect(model.peopleWithVoice.isEmpty)
        #expect(model.peopleNotRecognized.isEmpty)

        undo.undo()
        undo.undo()
        await model.peopleController.personRenameTask?.value
        await model.awaitVoiceWork()

        #expect(model.peopleController.people.map(\.name) == ["Anna", "Bruno"])
        let samples = await model.withVoiceStore { await $0.samples(for: anna.id) }
        #expect(samples.map(\.entryID) == ["elsewhere-Anna"])
        #expect(model.peopleWithVoice == [anna.id])
        #expect(model.peopleNotRecognized == [bruno.id])
    }

    private func source(_ name: String) throws -> String {
        let path = #filePath.replacingOccurrences(
            of: "ParolaAppTests/PersonDeleteUndoTests.swift",
            with: "ParolaApp/\(name).swift"
        )
        return try String(contentsOfFile: path, encoding: .utf8).split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    @Test("the delete still asks first, and no longer says it can't be undone")
    func confirmationStays() throws {
        let sheet = try source("Views/People/ManagePeopleSheet")
        #expect(sheet.contains(#".alert("Delete person", isPresented: isDeleting, presenting: deleting)"#))
        #expect(sheet.contains("⌘Z brings them back."))
        #expect(!sheet.contains("and that can't be undone"))
    }
}
