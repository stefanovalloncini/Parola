import AppKit
import Foundation
import SwiftUI
import Testing
@testable import Parola
import ParolaCore
import ParolaTestSupport

/// Every Move to Folder menu is built from `EntryFolderMenuItems`, and its New Folder… asks for the name before anything is made.
@MainActor
@Suite("A transcript's folder menu", .timeLimit(.minutes(1)))
struct EntryFolderMenuTests {
    let undo = UndoManager()

    private func makeModel(_ label: String) -> AppModel {
        let model = AppModel(skipBootstrap: true, defaults: temporaryDefaults(), libraryURL: makeTempLibraryURL(label))
        undo.groupsByEvent = false
        model.undoManager = undo
        return model
    }

    private func add(_ text: String, folder: UUID? = nil, to model: AppModel) async throws -> LibraryEntry {
        let entry = try await model.library.add(
            transcript: Transcript(segments: [TranscriptSegment(id: 0, start: 0, end: 1, text: text)], language: "en", modelName: "stub"),
            audioSource: nil,
            folderID: folder
        )
        await model.refreshLibraryAndWait()
        return entry
    }

    private func menu(_ model: AppModel, _ entries: [LibraryEntry]) -> NSMenu {
        let menu = NSHostingMenu(rootView: EntryFolderMenuItems(model: model, entries: entries))
        menu.update()
        return menu
    }

    private func titles(_ menu: NSMenu?) -> [String] {
        (menu?.items ?? []).map { $0.isSeparatorItem ? "—" : $0.title }
    }

    private func folderOf(_ id: LibraryEntry.ID, in model: AppModel) -> UUID? {
        model.libraryEntry(id: id).flatMap { model.libraryFolders.folderID(of: $0) }
    }

    @Test("the tree comes first with the transcript's folder checked, then New Folder…, then Remove from Folder only when it is filed")
    func itemsAndOrder() async throws {
        let model = makeModel("folder-menu-order")
        #expect(titles(menu(model, [try await add("loose", to: model)])) == ["New Folder…"])

        let clients = try await model.folderStore.create(named: "Clients")
        let acme = try await model.folderStore.create(named: "Acme", in: clients.id)
        _ = try await model.folderStore.create(named: "Archive")
        await model.reloadFolders()
        let filed = try await add("filed", folder: acme.id, to: model)
        let loose = try await add("loose two", to: model)

        let shown = menu(model, [filed])
        #expect(titles(shown) == ["Archive", "Clients", "—", "New Folder…", "Remove from Folder"])
        let nested = shown.items.first { $0.title == "Clients" }?.submenu
        #expect(titles(nested) == ["Clients", "—", "Acme"])
        #expect(nested?.items.last?.isEnabled == false, "the folder it is in can't be chosen again")
        #expect(titles(menu(model, [loose])) == ["Archive", "Clients", "—", "New Folder…"])
        #expect(titles(menu(model, [filed, loose])) == ["Archive", "Clients", "—", "New Folder…", "Remove from Folder"])

        shown.performActionForItem(at: try #require(shown.items.firstIndex { $0.title == "New Folder…" }))
        #expect(model.newFolderPrompt?.purpose == .entries([filed.id]))
        #expect(model.libraryFolders.folders.count == 3, "nothing is made before it has a name")
    }

    @Test("New Folder… files the transcript in the folder it names as one undo step, and Undo puts it back in its old folder")
    func namedFolderIsOneUndoStep() async throws {
        let model = makeModel("folder-menu-create")
        let clients = try await model.folderStore.create(named: "Clients")
        await model.reloadFolders()
        let entry = try await add("one", folder: clients.id, to: model)

        model.askForNewFolder(.entries([entry.id]))
        let prompt = try #require(model.newFolderPrompt)
        #expect(model.createPromptedFolder(named: "  Acme ", for: prompt))
        #expect(model.newFolderPrompt == nil)
        await waitUntil { model.libraryFolders.folders.contains { $0.name == "Acme" } && folderOf(entry.id, in: model) != clients.id }
        let acme = try #require(model.libraryFolders.folders.first { $0.name == "Acme" })
        #expect(acme.parentID == nil)
        #expect(folderOf(entry.id, in: model) == acme.id)
        #expect(model.libraryFolders.folders.map(\.name).sorted() == ["Acme", "Clients"])
        #expect(model.renamingFolderID == nil)
        #expect(undo.undoActionName == "Move to Folder")

        undo.undo()
        await waitUntil { !model.libraryFolders.contains(acme.id) && folderOf(entry.id, in: model) == clients.id }
        await model.settleFolderWork()
        #expect(folderOf(entry.id, in: model) == clients.id)
        #expect(!undo.canUndo, "the folder and the move were one step")

        undo.redo()
        await waitUntil { model.libraryFolders.contains(acme.id) && folderOf(entry.id, in: model) == acme.id }
    }

    @Test("Cancel makes nothing, and a name a top-level folder already has is refused with the prompt left open")
    func cancelAndClash() async throws {
        let model = makeModel("folder-menu-cancel")
        _ = try await model.folderStore.create(named: "Clients")
        await model.reloadFolders()
        let entry = try await add("one", to: model)

        model.askForNewFolder(.entries([entry.id]))
        let prompt = try #require(model.newFolderPrompt)
        #expect(model.newFolderNameClash("clients ") != nil)
        #expect(!model.createPromptedFolder(named: "clients ", for: prompt))
        #expect(!model.createPromptedFolder(named: "   ", for: prompt))
        #expect(model.newFolderPrompt == prompt)

        model.cancelNewFolderPrompt(prompt)
        #expect(model.newFolderPrompt == nil)
        #expect(!model.createPromptedFolder(named: "Acme", for: prompt), "a closed prompt makes nothing")
        await model.settleFolderWork()
        await model.reloadFolders()
        #expect(model.libraryFolders.folders.map(\.name) == ["Clients"])
        #expect(folderOf(entry.id, in: model) == nil)
        #expect(!undo.canUndo)
    }

    @Test("the command palette's New Folder… asks for the name, so Escape leaves no folder called New Folder")
    func paletteNewFolderAsksFirst() async throws {
        let model = makeModel("folder-menu-palette")
        let command = try #require(CommandRegistry.commands(for: model).first { $0.id == "newFolder" })

        command.run()
        let prompt = try #require(model.newFolderPrompt)
        #expect(prompt.purpose == .folder)
        model.cancelNewFolderPrompt(prompt)
        await model.settleFolderWork()
        await model.reloadFolders()
        #expect(model.libraryFolders.folders.isEmpty, "Cancel or Escape makes nothing")

        command.run()
        let named = try #require(model.newFolderPrompt)
        #expect(model.createPromptedFolder(named: "Clients", for: named))
        await waitUntil { model.libraryFolders.folders.map(\.name) == ["Clients"] }
        #expect(model.renamingFolderID == nil, "the sidebar isn't asked for a name it already has")
    }
}
