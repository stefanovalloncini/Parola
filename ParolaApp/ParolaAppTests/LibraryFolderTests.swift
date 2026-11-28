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

    @Test("Pin puts a folder first on the shelf and Undo takes it back; Edit Folder sets the look and refuses a sibling's name")
    func pinAndEdit() async throws {
        let model = makeModel("folder-pin")
        let clients = try await model.folderStore.create(named: "Clients")
        let notes = try await model.folderStore.create(named: "Notes")
        let acme = try await model.folderStore.create(named: "Acme", in: clients.id)
        await model.reloadFolders()
        _ = try await add("recent", folder: notes.id, to: model)
        await model.refreshLibraryAndWait()
        #expect(model.folderSummaries[notes.id]?.count == 1)
        #expect(Set(model.folderShelf.map(\.id)) == [clients.id, notes.id], "a subfolder is on the shelf only once pinned")

        model.setFolderPinned(acme.id, true)
        await model.settleFolderWork()
        #expect(model.folderShelf.map(\.id).first == acme.id)
        undo.undo()
        await model.settleFolderWork()
        #expect(model.libraryFolders.folder(id: acme.id)?.isPinned == false)

        let firstPin = Date(timeIntervalSince1970: 1_800_000_000)
        try await model.folderStore.setPinned(notes.id, true, at: firstPin)
        await model.reloadFolders()
        model.setFolderPinned(notes.id, false)
        await model.settleFolderWork()
        #expect(model.libraryFolders.folder(id: notes.id)?.isPinned == false)
        undo.undo()
        await model.settleFolderWork()
        #expect(model.libraryFolders.folder(id: notes.id)?.pinnedAt == firstPin, "undo of Unpin keeps the first pin date")

        #expect(model.folderNameClash("notes", renaming: clients.id) != nil)
        #expect(!model.applyFolderEdit(clients.id, name: "notes", color: .set(.teal), symbol: .set("briefcase")))
        #expect(model.libraryFolders.folder(id: clients.id)?.color == nil, "a refused edit changes nothing")
        model.editFolder(clients.id)
        #expect(model.applyFolderEdit(clients.id, name: "Clients", color: .set(.teal), symbol: .set("briefcase")))
        await model.settleFolderWork()
        #expect(model.folderEditor == nil)
        #expect(model.libraryFolders.folder(id: clients.id)?.tint == .teal)
        #expect(model.libraryFolders.folder(id: clients.id)?.symbol == "briefcase")

        let before = try #require(model.libraryFolders.folder(id: clients.id))
        #expect(model.applyFolderEdit(clients.id, name: "Customers"))
        await model.settleFolderWork()
        let renamed = try #require(model.libraryFolders.folder(id: clients.id))
        #expect(renamed.name == "Customers" && renamed.color == before.color && renamed.symbol == before.symbol)
        #expect(model.applyFolderEdit(clients.id, name: "Clients", color: .set(.red)))
        await model.settleFolderWork()
        #expect(undo.undoActionName == "Edit Folder", "one step that renames and restyles carries the edit's name")
        #expect(model.libraryFolders.folder(id: clients.id)?.symbol == "briefcase")

        model.beginFolderRename(acme.id)
        #expect(model.renamingFolderID == nil)
        #expect(model.folderEditor?.id == acme.id, "a subfolder has no sidebar row, so it is renamed in its sheet")
        model.askForNewFolder(.subfolder(clients.id))
        let prompt = try #require(model.newFolderPrompt)
        #expect(model.newFolderNameClash("acme", under: prompt.parentID) != nil)
        #expect(model.createPromptedFolder(named: "Beta", for: prompt))
        await model.settleFolderWork()
        #expect(model.libraryFolders.children(of: clients.id).map(\.name) == ["Acme", "Beta"])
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

@Suite("A folder's page")
struct FolderPageGroupingTests {
    private func entry(_ id: String, day: Int, folder: UUID?, pinned: Bool = false) -> LibraryEntry {
        var manifest = ParolaDocument.Manifest(
            createdAt: Date(timeIntervalSince1970: 1_800_000_000 + Double(day) * 86_400),
            originalAudioName: "\(id).wav", title: id, modelName: "stub", language: "en", pinned: pinned
        )
        manifest.folderID = folder
        return LibraryEntry(id: id, bundleURL: URL(fileURLWithPath: "/tmp/FolderPage/\(id).parola"), manifest: manifest)
    }

    @Test("lists the folder's own transcripts in the library's order, its pinned ones first under Pinned, and leaves its subfolders' to their cards")
    func ownRowsPinnedFirst() {
        let clients = UUID(), acme = UUID()
        let newestFirst = [
            entry("sub", day: 9, folder: acme),
            entry("new", day: 8, folder: clients),
            entry("pin-old", day: 2, folder: clients, pinned: true),
            entry("elsewhere", day: 7, folder: nil, pinned: true),
            entry("old", day: 1, folder: clients),
            entry("pin-new", day: 5, folder: clients, pinned: true),
        ]
        let rows = LibraryListContent.rows(
            from: newestFirst, category: nil, labelFilter: nil, languageFilter: nil, dateRange: .all, personFilter: nil,
            folder: [clients]
        )
        #expect(rows.map(\.id) == ["pin-old", "pin-new", "new", "old"])

        let groups = LibraryDateGroups.groups(
            for: rows.map { LibraryRowDisplay(entry: $0) }, sortOrder: .newest,
            now: Date(timeIntervalSince1970: 1_800_000_000 + 10 * 86_400), locale: Locale(identifier: "en_US")
        )
        #expect(groups.first?.id == LibraryListSection.pinnedID)
        #expect(groups.first?.title == "Pinned")
        #expect(groups.first?.rows.map(\.id) == ["pin-old", "pin-new"])
        #expect(groups.dropFirst().flatMap(\.rows).map(\.id) == ["new", "old"])
        #expect(LibraryListContent.pageCount(of: newestFirst, category: nil, person: nil, folder: [clients]) == 4)
    }
}

@Suite("Folder symbol names")
struct FolderSymbolNameTests {
    @Test("every symbol the picker offers has its own plain name, never the SF Symbol identifier")
    func everyChoiceIsNamed() {
        let names = FolderSymbol.choices.map(FolderSymbol.name(of:))
        #expect(Set(names).count == FolderSymbol.choices.count)
        #expect(zip(FolderSymbol.choices, names).allSatisfy { $0 != $1 && !$1.contains(".") })
        #expect(FolderSymbol.name(of: "person.2") == "People")
    }

    @Test("the names are in the Italian catalog")
    func namesAreTranslated() throws {
        let path = try #require(Bundle.main.path(forResource: "it", ofType: "lproj"))
        let italian = try #require(Bundle(path: path))
        #expect(String(localized: "Graduation Cap", bundle: italian) == "Tocco accademico")
        #expect(String(localized: "Light Bulb", bundle: italian) == "Lampadina")
    }
}
