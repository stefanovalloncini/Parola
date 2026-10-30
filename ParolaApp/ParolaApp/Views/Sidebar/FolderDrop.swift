import AppKit
import SwiftUI
import UniformTypeIdentifiers
import ParolaCore

extension UTType {
    static let parolaFolderDrag = UTType(exportedAs: "app.parola.folder-drag")
}

struct FolderDragItem: Transferable {
    let id: UUID

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .parolaFolderDrag) { Data($0.id.uuidString.utf8) }
    }
}

/// What a drop on a folder row carries, and what each kind does. The bridge reaches the same function a drop does.
enum FolderDrop {
    enum Payload: Equatable {
        case rows([LibraryEntry.ID])
        case folder(UUID)
        case files([URL])
    }

    /// Whether the system should show a drop as refused: a folder onto itself or one of its own subfolders.
    static func refuses(draggedFolder: UUID?, onto folderID: UUID, in tree: LibraryFolderTree) -> Bool {
        guard let draggedFolder else { return false }
        return tree.subtree(of: draggedFolder).contains(folderID)
    }

    @MainActor
    @discardableResult
    static func accept(_ payload: Payload, onto folderID: UUID, model: AppModel) -> Bool {
        guard model.libraryFolders.contains(folderID) else { return false }
        switch payload {
        case .rows(let ids):
            guard !ids.isEmpty else { return false }
            model.fileEntries(ids, in: folderID)
            return true
        case .folder(let id):
            return model.moveFolder(id, to: folderID)
        case .files(let urls):
            guard !urls.isEmpty else { return false }
            model.dropFiles(urls, into: folderID)
            return true
        }
    }

    static let types: [UTType] = [.parolaRowDrag, .parolaFolderDrag] + DragPasteboard.dropTypes
}

struct FolderRowDropDelegate: DropDelegate {
    let folderID: UUID
    let model: AppModel
    let setTargeted: (Bool) -> Void

    func validateDrop(info: DropInfo) -> Bool {
        if info.hasItemsConforming(to: [.parolaRowDrag, .parolaFolderDrag]) { return true }
        let kind = SplitDropDelegate.intake(on: NSPasteboard(name: .drag)).kind
        return kind != nil && kind != .unsupported
    }

    func dropEntered(info: DropInfo) {
        setTargeted(true)
        if !info.hasItemsConforming(to: [.parolaRowDrag, .parolaFolderDrag]) { model.dragOverFolder = folderID }
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        if info.hasItemsConforming(to: [.parolaRowDrag]) { return DropProposal(operation: .move) }
        if info.hasItemsConforming(to: [.parolaFolderDrag]) {
            let refused = FolderDrop.refuses(draggedFolder: model.draggingFolderID, onto: folderID, in: model.libraryFolders)
            return DropProposal(operation: refused ? .forbidden : .move)
        }
        return DropProposal(operation: .copy)
    }

    func dropExited(info: DropInfo) {
        setTargeted(false)
        model.dragOverFolder = nil
    }

    func performDrop(info: DropInfo) -> Bool {
        setTargeted(false)
        model.dragOverFolder = nil
        let folderID = folderID
        let rows = info.itemProviders(for: [.parolaRowDrag])
        if !rows.isEmpty {
            Task { @MainActor [model] in
                let ids = await Self.strings(from: rows, type: .parolaRowDrag)
                FolderDrop.accept(.rows(ids), onto: folderID, model: model)
            }
            return true
        }
        let folders = info.itemProviders(for: [.parolaFolderDrag])
        if !folders.isEmpty {
            Task { @MainActor [model] in
                guard let id = await Self.strings(from: folders, type: .parolaFolderDrag).first.flatMap(UUID.init(uuidString:)) else { return }
                FolderDrop.accept(.folder(id), onto: folderID, model: model)
            }
            return true
        }
        let pasteboard = NSPasteboard(name: .drag)
        let urls = DragPasteboard.urls(on: pasteboard)
        if !urls.isEmpty {
            FolderDrop.accept(.files(urls), onto: folderID, model: model)
            return true
        }
        let promises = DragPasteboard.mediaPromises(on: pasteboard)
        guard !promises.isEmpty else { return false }
        DragPasteboard.receive(promises) { [model] file in
            FolderDrop.accept(.files([file]), onto: folderID, model: model)
        }
        return true
    }

    /// Only the small data type the row put on its drag; the file representation that copies the bundle is never asked for.
    private static func strings(from providers: [NSItemProvider], type: UTType) async -> [String] {
        var found: [String] = []
        for provider in providers {
            let data: Data? = await withCheckedContinuation { continuation in
                provider.loadDataRepresentation(forTypeIdentifier: type.identifier) { data, _ in continuation.resume(returning: data) }
            }
            if let data, let text = String(data: data, encoding: .utf8), !text.isEmpty { found.append(text) }
        }
        return found
    }
}
