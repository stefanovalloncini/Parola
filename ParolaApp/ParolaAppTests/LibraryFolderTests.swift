import Foundation
import Testing
@testable import Parola
import ParolaCore
import ParolaTestSupport

@MainActor
@Suite("Deleting a library folder", .timeLimit(.minutes(1)))
struct LibraryFolderDeleteTests {
    let undo = UndoManager()

    private func makeModel(_ label: String) -> AppModel {
        let model = AppModel(skipBootstrap: true, defaults: temporaryDefaults(), libraryURL: makeTempLibraryURL(label))
        undo.groupsByEvent = false
        model.undoManager = undo
        return model
    }

    private func add(_ text: String, folder: UUID, to model: AppModel) async throws -> LibraryEntry {
        try await model.library.add(
            transcript: Transcript(
                segments: [TranscriptSegment(id: 0, start: 0, end: 1, text: text)],
                language: "en",
                modelName: "stub"
            ),
            audioSource: nil,
            folderID: folder
        )
    }

    @Test("Delete keeps every transcript, and Undo puts back the folders and each entry's own folder")
    func deleteKeepsTranscripts() async throws {
        let model = makeModel("folder-delete")
        let clients = try await model.folderStore.create(named: "Clients")
        let acme = try await model.folderStore.create(named: "Acme", in: clients.id)
        await model.reloadFolders()
        let inClients = try await add("one", folder: clients.id, to: model)
        let inAcme = try await add("two", folder: acme.id, to: model)
        let trashed = try await add("three", folder: acme.id, to: model)
        try await model.library.delete(trashed.id)
        await model.refreshLibraryAndWait()
        #expect(model.libraryEntries.count == 2)
        #expect(model.deletedEntries.map(\.id) == [trashed.id])
        #expect(model.folderCounts[clients.id] == 2)

        model.deleteFolder(clients.id)
        await model.settleFolderWork()
        #expect(undo.undoActionName == "Delete Folder")
        #expect(model.libraryFolders.isEmpty)
        #expect(Set(model.libraryEntries.map(\.id)) == [inClients.id, inAcme.id])
        #expect(model.deletedEntries.map(\.id) == [trashed.id])
        #expect((model.libraryEntries + model.deletedEntries).allSatisfy { $0.folderID == nil })

        undo.undo()
        await model.settleFolderWork()
        #expect(model.libraryFolders.contains(clients.id))
        #expect(model.libraryFolders.folder(id: acme.id)?.parentID == clients.id)
        let filed = Dictionary(uniqueKeysWithValues: (model.libraryEntries + model.deletedEntries).map { ($0.id, $0.folderID) })
        #expect(filed == [inClients.id: clients.id, inAcme.id: acme.id, trashed.id: acme.id])
        #expect(model.libraryEntries.count == 2 && model.deletedEntries.count == 1)
    }
}
