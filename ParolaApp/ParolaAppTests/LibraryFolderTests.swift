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

@MainActor
@Suite("Folders noted for a run", .timeLimit(.minutes(1)))
struct IntakeFolderLifetimeTests {
    private func makeModel(_ label: String) async throws -> (AppModel, UUID) {
        let model = AppModel(skipBootstrap: true, defaults: temporaryDefaults(), libraryURL: makeTempLibraryURL(label))
        let folder = try await model.folderStore.create(named: "Clients")
        await model.reloadFolders()
        return (model, folder.id)
    }

    @Test("Stopping work forgets the folders of what ran, and keeps those of what still waits")
    func stoppedWorkForgetsItsFolders() async throws {
        let (model, folder) = try await makeModel("intake-stop")
        let running = URL(fileURLWithPath: "/tmp/intake-running.wav")
        let waiting = URL(fileURLWithPath: "/tmp/intake-waiting.wav")
        model.noteIntake([running, waiting], folder: folder)
        model.noteIntake(link: "https://example.com/a", folder: folder)
        model.noteIntake(link: "https://example.com/b", folder: folder)
        model.deferredArrivals = [waiting]
        model.deferredLinks = [.transcribe("https://example.com/b")]

        model.forgetIntakeFoldersOfStoppedWork()

        #expect(model.takeIntakeFolder(for: running) == nil)
        #expect(model.takeIntakeFolder(for: waiting) == folder)
        #expect(model.takeIntakeFolder("https://example.com/a") == nil)
        #expect(model.takeIntakeFolder("https://example.com/b") == folder)
    }

    @Test("A failed run's folder waits for its Retry, and only for that item")
    func failedRunKeepsItsFolderForRetry() async throws {
        let (model, folder) = try await makeModel("intake-retry")
        let failed = URL(fileURLWithPath: "/tmp/intake-failed.wav")
        let key = AppModel.intakeKey(failed)
        model.noteIntake([failed], folder: folder)

        model.setAsideIntakeFolder(key)
        #expect(model.takeIntakeFolder(for: failed) == nil)

        model.restoreFailedIntakeFolder(for: AppModel.intakeKey(URL(fileURLWithPath: "/tmp/other.wav")))
        #expect(model.takeIntakeFolder(for: failed) == nil)

        model.restoreFailedIntakeFolder(for: key)
        #expect(model.takeIntakeFolder(for: failed) == folder)
    }
}
