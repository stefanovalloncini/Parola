import Foundation
import ParolaCore

/// Edits to one library entry, through the actions its rows and its page take, so the window shows them and Undo takes most of them back.
extension ParolaAutomationServer {
    func entryEditCommands() -> [AutomationCommand] {
        let id = AutomationCommand.Argument(name: "id", kind: .string(), required: true, summary: "Library entry ID")
        return [
            AutomationCommand(
                name: "renameEntry",
                area: .library,
                summary: "Gives a library entry a title, as Rename does. One undo step. Replies {id, title, previousTitle}.",
                kind: .mutating,
                args: [id, .init(name: "title", kind: .string(), required: true, summary: "The new title, on one line")],
                handler: { args, ctx in
                    let title = try args.line("title", limit: 200)
                    let entry = try await Self.entryToEdit(args, in: ctx.model)
                    await ctx.model.renameEntry(entry.id, to: title)?.value
                    await ctx.model.refreshLibraryAndWait()
                    guard ctx.model.libraryEntry(id: entry.id)?.title == title else {
                        throw AutomationError.internal("the title was not saved")
                    }
                    return .object(["id": .string(entry.id), "title": .string(title), "previousTitle": .string(entry.title)])
                }
            ),

            AutomationCommand(
                name: "setEntryLabels",
                area: .library,
                summary: "Leaves a library entry with exactly these labels; an empty list takes them all off. keepExisting adds them to the ones it has instead. One undo step. Replies {id, labels, previousLabels}.",
                kind: .mutating,
                args: [
                    id,
                    .init(name: "labels", kind: .stringArray, required: true, summary: "Label names"),
                    .init(name: "keepExisting", kind: .boolean, required: false, summary: "Keep the entry's other labels", defaultValue: .bool(false)),
                ],
                handler: { args, ctx in
                    let names = try args.stringArray("labels").map { try AutomationArgs.line($0, in: "labels", limit: 200) }
                    let entry = try await Self.entryToEdit(args, in: ctx.model)
                    let labels = ctx.model.labels
                    let previous = labels.labels(for: entry.id)
                    let keepsExisting = try args.optionalBool("keepExisting") ?? false
                    labels.setLabels(keepsExisting ? previous + names : names, on: entry.id)
                    let wanted = labels.labels(for: entry.id)
                    await labels.awaitLabelWrites(for: entry.id)
                    guard ctx.model.libraryEntry(id: entry.id)?.labels == wanted else {
                        throw AutomationError.internal("the labels were not saved")
                    }
                    return .object([
                        "id": .string(entry.id),
                        "labels": .array(wanted.map { .string($0) }),
                        "previousLabels": .array(previous.map { .string($0) }),
                    ])
                }
            ),

            AutomationCommand(
                name: "moveEntryToFolder",
                area: .library,
                summary: "Files a library entry in the folder at a path such as Clients/Acme, which has to exist; an empty path takes it out of its folder. One undo step. Replies {id, folder, previousFolder}, each a path or null.",
                kind: .mutating,
                args: [id, .init(name: "folder", kind: .string(), required: true, summary: "Folder path, or an empty string for none")],
                handler: { args, ctx in
                    let model = ctx.model
                    await model.reloadFoldersIfChangedElsewhere().value
                    await model.settleFolderWork()
                    let entry = try await Self.entryToEdit(args, in: model)
                    let previous = model.libraryFolders.folderID(of: entry)
                    let target: UUID?
                    do {
                        target = try args.optionalString("folder").map { try model.libraryFolders.resolve(path: $0).id }
                    } catch let error as LibraryFolderPathError {
                        throw AutomationError.invalidArgs(field: "folder", reason: error.localizedDescription)
                    }
                    if target != previous {
                        model.fileEntries([entry.id], in: target)
                        await model.settleFolderWork()
                        guard model.libraryEntry(id: entry.id).flatMap(model.libraryFolders.folderID(of:)) == target else {
                            throw AutomationError.internal("the entry was not moved")
                        }
                    }
                    let path = { (folder: UUID?) in folder.flatMap(model.libraryFolders.path(of:)).map(AutomationValue.string) ?? .null }
                    return .object(["id": .string(entry.id), "folder": path(target), "previousFolder": path(previous)])
                }
            ),

            AutomationCommand(
                name: "addEntryNote",
                area: .library,
                summary: "Adds one line to a library entry's Notes, beside the lines already there. Replies {id, note: {id, time, text}, noteCount}.",
                kind: .mutating,
                args: [
                    id,
                    .init(name: "text", kind: .string(), required: true, summary: "The line"),
                    .init(name: "time", kind: .double, required: false, summary: "The moment it is about, in seconds from the start", defaultValue: .int(0)),
                ],
                handler: { args, ctx in
                    let text = try args.line("text", limit: 2_000)
                    let time = try args.optionalDouble("time") ?? 0
                    let entry = try await Self.entryToEdit(args, in: ctx.model)
                    guard time.isFinite, time >= 0, time <= entry.durationSeconds ?? .infinity else {
                        throw AutomationError.invalidArgs(field: "time", reason: "must be a moment of the recording, in seconds")
                    }
                    let note = TakeNote(time: time, text: text)
                    try await EntryNotes.append(note, to: entry.id, model: ctx.model)
                    guard let saved = ctx.model.libraryEntry(id: entry.id), saved.takeNotes.contains(where: { $0.id == note.id }) else {
                        throw AutomationError.internal("the note was not saved")
                    }
                    return .object([
                        "id": .string(entry.id),
                        "note": .object(["id": .string(note.id.uuidString), "time": .double(time), "text": .string(text)]),
                        "noteCount": .int(saved.takeNotes.count),
                    ])
                }
            ),
        ]
    }

    /// The entry a command may change: one in the library, not in Recently Deleted and not being trimmed. One the MCP server or the CLI has just saved is looked for on disk first.
    private static func entryToEdit(_ args: AutomationArgs, in model: AppModel) async throws -> LibraryEntry {
        let id = try args.string("id")
        if model.libraryEntry(id: id) == nil {
            await model.refreshLibraryIfChangedElsewhere().value
            await model.refreshLibraryAndWait()
        }
        guard let entry = model.libraryEntry(id: id) else {
            guard !model.deletedEntries.contains(where: { $0.id == id }) else {
                throw AutomationError.precondition("that entry is in Recently Deleted; it can be changed once someone restores it")
            }
            throw AutomationError.notFound(kind: "entry", id: id)
        }
        guard !model.entryTrims.isBusy(id) else {
            throw AutomationError.precondition("that entry's audio is being trimmed; try again when it is done")
        }
        return entry
    }
}
