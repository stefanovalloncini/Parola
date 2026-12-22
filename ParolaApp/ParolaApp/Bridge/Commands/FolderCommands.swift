import Foundation
import ParolaCore

extension ParolaAutomationServer {
    func folderCommands() -> [AutomationCommand] {
        [
            AutomationCommand(
                name: "listFolders",
                area: .library,
                summary: "Lists the library folders, read fresh from disk as an activation does, parents before their subfolders: id, name, parentID, path and count (transcripts in the folder and its subfolders).",
                kind: .sync,
                handler: { _, ctx in
                    await ctx.model.reloadFoldersIfChangedElsewhere().value
                    return .object(["folders": Self.foldersState(ctx.model)])
                }
            ),

            AutomationCommand(
                name: "createFolder",
                area: .library,
                summary: "Creates a folder, at the top level or inside parentID, and replies once it is on disk. A taken name is refused. Undo with `undo`.",
                kind: .mutating,
                args: [
                    .init(name: "name", kind: .string(), required: true, summary: "The folder's name; a \"/\" becomes \"-\""),
                    .init(name: "parentID", kind: .string(), required: false, summary: "Folder id from listFolders; omit for the top level"),
                ],
                handler: { args, ctx in
                    let model = ctx.model
                    let parent = try Self.optionalFolderID(args, "parentID", in: model)
                    let name = LibraryFolder.cleanedName(try args.string("name"))
                    guard !name.isEmpty else { throw AutomationError.invalidArgs(field: "name", reason: "must not be empty") }
                    guard !model.libraryFolders.isNameTaken(name, under: parent) else {
                        throw AutomationError.precondition("a folder named \(name) is already there")
                    }
                    guard let folder = await model.newFolder(named: name, in: parent, editing: false).value else {
                        throw AutomationError.internal("the folder was not created")
                    }
                    return .object(["id": .string(folder.id.uuidString), "name": .string(folder.name), "folders": Self.foldersState(model)])
                }
            ),

            AutomationCommand(
                name: "renameFolder",
                area: .library,
                summary: "Renames a folder the way the inline field does: an empty name keeps the old one, a name a sibling has is refused.",
                kind: .mutating,
                args: [
                    .init(name: "id", kind: .string(), required: true, summary: "Folder id from listFolders"),
                    .init(name: "name", kind: .string(), required: true, summary: "The new name"),
                ],
                handler: { args, ctx in
                    let model = ctx.model
                    let id = try Self.folderID(args, "id", in: model)
                    let accepted = model.renameFolder(id, to: try args.string("name"))
                    await model.settleFolderWork()
                    return .object(["renamed": .bool(accepted), "alert": Self.alertState(model), "folders": Self.foldersState(model)])
                }
            ),

            AutomationCommand(
                name: "moveFolder",
                area: .library,
                summary: "Moves a folder, with its subfolders, inside parentID or to the top level. Refused onto itself or a descendant, and onto a parent that has a folder of that name.",
                kind: .mutating,
                args: [
                    .init(name: "id", kind: .string(), required: true, summary: "Folder id from listFolders"),
                    .init(name: "parentID", kind: .string(), required: false, summary: "Folder id of the new parent; omit or null for the top level"),
                ],
                handler: { args, ctx in
                    let model = ctx.model
                    let id = try Self.folderID(args, "id", in: model)
                    let parent = try Self.optionalFolderID(args, "parentID", in: model)
                    let accepted = parent.map { FolderDrop.accept(.folder(id), onto: $0, model: model) } ?? model.moveFolder(id, to: nil)
                    await model.settleFolderWork()
                    return .object(["moved": .bool(accepted), "alert": Self.alertState(model), "folders": Self.foldersState(model)])
                }
            ),

            AutomationCommand(
                name: "deleteFolder",
                area: .library,
                summary: "Deletes a folder and its subfolders; no transcript is deleted, they are unfiled. confirm false does what the menu does: asks first when the folders hold transcripts (see getState.pendingFolderDelete). confirm true deletes at once.",
                kind: .mutating,
                args: [
                    .init(name: "id", kind: .string(), required: true, summary: "Folder id from listFolders"),
                    .init(name: "confirm", kind: .boolean, required: false, summary: "true skips the alert", defaultValue: .bool(false)),
                ],
                handler: { args, ctx in
                    let model = ctx.model
                    let id = try Self.folderID(args, "id", in: model)
                    let confirmed = (try args.optionalBool("confirm")) == true
                    if confirmed {
                        model.deleteFolder(id)
                    } else {
                        model.requestDeleteFolder(id)
                    }
                    await model.settleFolderWork()
                    if confirmed, let pending = model.pendingFolderDelete, model.libraryFolders.folder(id: pending.id) == nil {
                        model.cancelFolderDelete()
                    }
                    return .object(["pendingFolderDelete": Self.pendingDeleteState(model), "folders": Self.foldersState(model)])
                }
            ),

            AutomationCommand(
                name: "browseFolder",
                area: .library,
                summary: "Shows a folder's page, the way its sidebar row does.",
                kind: .mutating,
                args: [
                    .init(name: "id", kind: .string(), required: true, summary: "Folder id from listFolders"),
                ],
                handler: { args, ctx in
                    let model = ctx.model
                    model.browseFolder(try Self.folderID(args, "id", in: model))
                    await model.awaitTranscriptClose()
                    return .object([
                        "route": .string(model.route.rawValue),
                        "folderFilter": model.folderFilter.map { .string($0.uuidString) } ?? .null,
                    ])
                }
            ),

            AutomationCommand(
                name: "moveEntriesToFolder",
                area: .library,
                summary: "Files library entries in a folder, the way dropping rows on its sidebar row does; a null folderID unfiles them. One undo step.",
                kind: .mutating,
                args: [
                    .init(name: "ids", kind: .stringArray, required: true, summary: "Library entry IDs"),
                    .init(name: "folderID", kind: .string(), required: false, summary: "Folder id from listFolders; omit or null to unfile"),
                ],
                handler: { args, ctx in
                    let model = ctx.model
                    let ids = try args.stringArray("ids")
                    guard !ids.isEmpty else { throw AutomationError.invalidArgs(field: "ids", reason: "must not be empty") }
                    if let folder = try Self.optionalFolderID(args, "folderID", in: model) {
                        FolderDrop.accept(.rows(ids), onto: folder, model: model)
                    } else {
                        model.fileEntries(ids, in: nil)
                    }
                    await model.settleFolderWork()
                    return .object(["count": .int(ids.count), "folders": Self.foldersState(model)])
                }
            ),

            AutomationCommand(
                name: "styleFolder",
                area: .library,
                summary: "Sets a folder's colour and symbol as the Edit Folder sheet does; an omitted or null field clears it. Colours: blue, teal, green, yellow, orange, red, pink, purple, graphite. One undo step.",
                kind: .mutating,
                args: [
                    .init(name: "id", kind: .string(), required: true, summary: "Folder id from listFolders"),
                    .init(name: "color", kind: .string(), required: false, summary: "A colour name, or null for none"),
                    .init(name: "symbol", kind: .string(), required: false, summary: "An SF Symbol name, or null for the plain folder"),
                ],
                handler: { args, ctx in
                    let model = ctx.model
                    let id = try Self.folderID(args, "id", in: model)
                    let colorName = try args.optionalString("color")
                    let tint = LibraryTint(stored: colorName)
                    if colorName != nil, tint == nil {
                        throw AutomationError.invalidArgs(field: "color", reason: "must be one of \(LibraryTint.allCases.map(\.rawValue).joined(separator: ", "))")
                    }
                    let name = model.libraryFolders.folder(id: id)?.name ?? ""
                    model.applyFolderEdit(id, name: name, color: .set(tint), symbol: .set(try args.optionalString("symbol")))
                    await model.settleFolderWork()
                    return .object(["folders": Self.foldersState(model)])
                }
            ),

            AutomationCommand(
                name: "pinFolder",
                area: .library,
                summary: "Pins a folder to the front of the Library's folder shelf, or unpins it with pinned false. One undo step.",
                kind: .mutating,
                args: [
                    .init(name: "id", kind: .string(), required: true, summary: "Folder id from listFolders"),
                    .init(name: "pinned", kind: .boolean, required: false, summary: "Defaults to true"),
                ],
                handler: { args, ctx in
                    let model = ctx.model
                    let id = try Self.folderID(args, "id", in: model)
                    model.setFolderPinned(id, try args.optionalBool("pinned") ?? true)
                    await model.settleFolderWork()
                    return .object(["folders": Self.foldersState(model), "shelf": .array(model.folderShelf.map { .string($0.id.uuidString) })])
                }
            ),

            AutomationCommand(
                name: "openFolderEditor",
                area: .test,
                summary: "Test mode only: opens a folder's Edit Folder sheet, so it can be captured; no id closes it.",
                kind: .mutating,
                args: [
                    .init(name: "id", kind: .string(), required: false, summary: "Folder id from listFolders"),
                ],
                handler: { args, ctx in
                    guard ctx.model.mode == .test else { throw AutomationError.precondition("test mode only") }
                    guard let id = try Self.optionalFolderID(args, "id", in: ctx.model) else {
                        ctx.model.folderEditor = nil
                        return .object(["open": .bool(false)])
                    }
                    ctx.model.editFolder(id)
                    return .object(["open": .bool(ctx.model.folderEditor != nil)])
                }
            ),

            AutomationCommand(
                name: "openFolderMove",
                area: .test,
                summary: "Test mode only: opens the Move to Folder popover on an entry's folder chip in a library list. The row has to be on screen.",
                kind: .mutating,
                args: [
                    .init(name: "entryID", kind: .string(), required: true, summary: "Entry id from listEntries"),
                ],
                handler: { args, ctx in
                    guard ctx.model.mode == .test else { throw AutomationError.precondition("test mode only") }
                    ctx.model.folderMoveRequest = try args.string("entryID")
                    return .object(["requested": .bool(true)])
                }
            ),

            AutomationCommand(
                name: "beginFolderRename",
                area: .test,
                summary: "Test mode only: opens a folder's name for editing in the sidebar, so the inline field can be captured; a subfolder, which has no sidebar row, opens its Edit Folder sheet.",
                kind: .mutating,
                args: [
                    .init(name: "id", kind: .string(), required: true, summary: "Folder id from listFolders"),
                ],
                handler: { args, ctx in
                    guard ctx.model.mode == .test else { throw AutomationError.precondition("test mode only") }
                    let id = try Self.folderID(args, "id", in: ctx.model)
                    ctx.model.beginFolderRename(id)
                    return .object([
                        "renamingFolderID": ctx.model.renamingFolderID.map { .string($0.uuidString) } ?? .null,
                        "editorFolderID": ctx.model.folderEditor.map { .string($0.id.uuidString) } ?? .null,
                    ])
                }
            ),

            AutomationCommand(
                name: "undo",
                area: .test,
                summary: "Test mode only: Edit ▸ Undo on the main window's undo manager. Replies the undone action's name, empty when there was nothing to undo.",
                kind: .mutating,
                handler: { _, ctx in
                    guard ctx.model.mode == .test else { throw AutomationError.precondition("test mode only") }
                    guard let manager = ctx.model.undoManager, manager.canUndo else {
                        return .object(["undone": .string("")])
                    }
                    let name = manager.undoActionName
                    manager.undo()
                    await ctx.model.settleFolderWork()
                    return .object(["undone": .string(name)])
                }
            ),

            AutomationCommand(
                name: "redo",
                area: .test,
                summary: "Test mode only: Edit ▸ Redo on the main window's undo manager. Replies the redone action's name, empty when there was nothing to redo.",
                kind: .mutating,
                handler: { _, ctx in
                    guard ctx.model.mode == .test else { throw AutomationError.precondition("test mode only") }
                    guard let manager = ctx.model.undoManager, manager.canRedo else {
                        return .object(["redone": .string("")])
                    }
                    let name = manager.redoActionName
                    manager.redo()
                    await ctx.model.settleFolderWork()
                    return .object(["redone": .string(name)])
                }
            ),

            AutomationCommand(
                name: "getEditState",
                area: .test,
                summary: "Test mode only: the open entry, the main window's playhead (time, playing, segment, word), the Undo and Redo names, and whether a transcript save is still pending.",
                kind: .sync,
                handler: { _, ctx in
                    guard ctx.model.mode == .test else { throw AutomationError.precondition("test mode only") }
                    let model = ctx.model
                    let manager = model.undoManager
                    return .object([
                        "selectedEntryID": model.selectedEntryID.map { .string($0) } ?? .null,
                        "currentTime": .double(model.currentTimeSeconds),
                        "isPlaying": .bool(model.isPlaying),
                        "currentSegmentID": model.currentSegmentID.map { .int($0) } ?? .null,
                        "currentWordID": model.currentWordID.map { .string($0) } ?? .null,
                        "undoName": .string(manager?.canUndo == true ? manager?.undoActionName ?? "" : ""),
                        "redoName": .string(manager?.canRedo == true ? manager?.redoActionName ?? "" : ""),
                        "savePending": .bool(model.pendingTranscriptSaveTask != nil),
                    ])
                }
            ),
        ]
    }

    static func foldersState(_ model: AppModel) -> AutomationValue {
        .array(model.libraryFolders.paths().map { item in
            .object([
                "id": .string(item.folder.id.uuidString),
                "name": .string(item.folder.name),
                "parentID": item.folder.parentID.map { .string($0.uuidString) } ?? .null,
                "path": .string(item.path),
                "count": .int(model.folderCounts[item.folder.id] ?? 0),
                "color": item.folder.color.map { .string($0) } ?? .null,
                "symbol": item.folder.symbol.map { .string($0) } ?? .null,
                "pinned": .bool(item.folder.isPinned),
            ])
        })
    }

    static func pendingDeleteState(_ model: AppModel) -> AutomationValue {
        guard let pending = model.pendingFolderDelete else { return .null }
        return .object([
            "id": .string(pending.id.uuidString),
            "name": .string(pending.name),
            "transcripts": .int(pending.transcripts),
            "hasSubfolders": .bool(pending.hasSubfolders),
            "title": .string(pending.title),
            "message": .string(pending.message),
        ])
    }

    static func alertState(_ model: AppModel) -> AutomationValue {
        guard let alert = model.folderAlert else { return .null }
        return .object(["title": .string(alert.title), "message": .string(alert.message)])
    }

    static func folderID(_ args: AutomationArgs, _ key: String, in model: AppModel) throws -> UUID {
        let text = try args.string(key)
        guard let id = UUID(uuidString: text) else {
            throw AutomationError.invalidArgs(field: key, reason: "must be a folder id from listFolders")
        }
        guard model.libraryFolders.contains(id) else { throw AutomationError.notFound(kind: "folder", id: text) }
        return id
    }

    static func optionalFolderID(_ args: AutomationArgs, _ key: String, in model: AppModel) throws -> UUID? {
        guard try args.optionalString(key) != nil else { return nil }
        return try folderID(args, key, in: model)
    }
}
