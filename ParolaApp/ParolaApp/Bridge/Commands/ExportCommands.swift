import Foundation
import ParolaCore

extension ParolaAutomationServer {
    func exportCommands() -> [AutomationCommand] {
        [
            AutomationCommand(
                name: "openExportSheet",
                area: .transcript,
                summary: "Opens the Export sheet on the loaded transcript.",
                kind: .mutating,
                followsWith: ["setExportSpec", "getState"],
                handler: { _, ctx in
                    ctx.model.openExportSheet()
                    guard ctx.model.exportSheetOpen else {
                        throw AutomationError.precondition("no transcript to export")
                    }
                    return .object([
                        "open": .bool(true),
                        "spec": ParolaAutomationServer.encode(ctx.model.exportSheetSpec),
                    ])
                }
            ),

            AutomationCommand(
                name: "setExportSpec",
                area: .transcript,
                summary: "Merges the given fields over the Export sheet's spec.",
                kind: .mutating,
                args: [
                    .init(name: "spec", kind: .object, required: true, summary: "ExportSpec fields to merge over the current spec"),
                ],
                handler: { args, ctx in
                    let merged = try ctx.model.mergedExportSpec(overriding: try args.object("spec"))
                    ctx.model.setExportSpec(merged)
                    return .object(["spec": ParolaAutomationServer.encode(ctx.model.exportSheetSpec)])
                }
            ),

            AutomationCommand(
                name: "exportWithSpec",
                area: .transcript,
                summary: "Writes the loaded transcript to a path with the given spec.",
                kind: .async,
                args: [
                    .init(name: "spec", kind: .object, required: true, summary: "ExportSpec fields to merge over the current spec"),
                    .init(name: "path", kind: .string(), required: true, summary: "Absolute path of the file to write"),
                ],
                asksFirst: { args, _ in .file(named: "path", in: args) },
                handler: { args, ctx in
                    let spec = try ctx.model.mergedExportSpec(overriding: try args.object("spec"))
                    let url = URL(fileURLWithPath: try args.string("path"))
                    try await ctx.model.exportTranscript(spec: spec, to: url)
                    return .object(["path": .string(url.path), "format": .string(spec.format.rawValue)])
                }
            ),

            AutomationCommand(
                name: "exportAudio",
                area: .transcript,
                summary: "Copies a library entry's stored audio or video, byte for byte, to a path.",
                kind: .async,
                args: [
                    .init(name: "entryID", kind: .string(), required: true, summary: "The entry's id, from listEntries"),
                    .init(name: "path", kind: .string(), required: true, summary: "Absolute path of the file to write"),
                ],
                asksFirst: { args, _ in .file(named: "path", in: args) },
                handler: { args, ctx in
                    let id = try args.string("entryID")
                    let url = URL(fileURLWithPath: try args.string("path"))
                    try await ctx.model.exportAudio(of: id, to: url)
                    return .object(["path": .string(url.path)])
                }
            ),

            AutomationCommand(
                name: "setExportPresets",
                area: .settings,
                summary: "Replaces the saved export presets. Built-ins are kept and re-stamped.",
                kind: .mutating,
                args: [
                    .init(name: "presets", kind: .any, required: true, summary: "Array of ExportPreset objects"),
                ],
                handler: { args, ctx in
                    guard case .array(let raw)? = args.rawValue("presets") else {
                        throw AutomationError.invalidArgs(field: "presets", reason: "must be an array of presets")
                    }
                    let json = raw.map(\.jsonObject)
                    guard let data = try? JSONSerialization.data(withJSONObject: json),
                          let decoded = try? JSONDecoder().decode([ExportPreset].self, from: data) else {
                        throw AutomationError.invalidArgs(field: "presets", reason: "could not decode the given presets")
                    }
                    ctx.model.setExportPresets(decoded)
                    return .object(["exportPresets": ParolaAutomationServer.encode(ctx.model.exportPresets)])
                }
            ),

            AutomationCommand(
                name: "addWatchedFolder",
                area: .test,
                summary: "Test mode: Watched Folders' Add Folder with the folder panel answered by path, so the folder starts being watched. Replies {folders, error}: the watched paths, and the pane's error line when the add was refused.",
                kind: .mutating,
                args: [
                    .init(name: "path", kind: .string(), required: true, summary: "Absolute path of the folder to watch"),
                ],
                handler: { args, ctx in
                    guard let picker = ctx.model.filePicker as? TestFilePicker else {
                        throw AutomationError.precondition("file picker is not a TestFilePicker")
                    }
                    await picker.queueFolderResponse(URL(fileURLWithPath: try args.string("path"), isDirectory: true))
                    let store = ctx.model.watchedFolders
                    await store.addFolderFromPanel()
                    return .object([
                        "folders": .array(store.folders.map { .string($0.displayPath) }),
                        "error": store.lastError.map { .string($0) } ?? .null,
                    ])
                }
            ),

            AutomationCommand(
                name: "openWatchedFolderOptions",
                area: .test,
                summary: "Test mode: opens one watched folder's Options sheet in the Watched Folders pane, which has to be on screen; no id closes it. Replies {open}.",
                kind: .mutating,
                args: [
                    .init(name: "id", kind: .string(), required: false, summary: "The folder's id, from getSettings watchedFolders"),
                ],
                handler: { args, ctx in
                    guard let store = ctx.model.watchedFoldersIfWatching else {
                        throw AutomationError.precondition("Watched Folders isn't running; open its Settings pane first")
                    }
                    guard let raw = try args.optionalString("id") else {
                        store.optionsSheetFolderID = nil
                        return .object(["open": .null])
                    }
                    guard let id = UUID(uuidString: raw), store.folders.contains(where: { $0.id == id }) else {
                        throw AutomationError.invalidArgs(field: "id", reason: "no watched folder has this id")
                    }
                    store.optionsSheetFolderID = id
                    return .object(["open": .string(id.uuidString)])
                }
            ),

            AutomationCommand(
                name: "setWatchedFolderOptions",
                area: .test,
                summary: "Test mode: sets fields of one watched folder's options, as the Options sheet does. Replies {id, options}.",
                kind: .mutating,
                args: [
                    .init(name: "id", kind: .string(), required: true, summary: "The folder's id, from getSettings watchedFolders"),
                    .init(name: "autoTranscribe", kind: .boolean, required: false, summary: "False sends new files to Batch as pending jobs"),
                    .init(name: "includeSubfolders", kind: .boolean, required: false, summary: "False watches the folder itself only"),
                    .init(name: "saveToLibrary", kind: .boolean, required: false, summary: "False exports the transcript and keeps nothing in the library"),
                    .init(name: "exportPresetIDs", kind: .stringArray, required: false, summary: "Export preset ids, in order; replaces the list"),
                    .init(name: "exportTo", kind: .string(), required: false, summary: "nextToFile or autoExportFolder"),
                    .init(name: "libraryFolderID", kind: .string(), required: false, summary: "Folder id from listFolders that new transcripts are filed in; null clears it"),
                    .init(name: "transcriptionServiceID", kind: .string(), required: false, summary: "Id of an AI service that transcribes, from getState aiServices, that new files are sent to; null keeps them on this Mac"),
                    .init(name: "exportRecording", kind: .boolean, required: false, summary: "True copies each new file to the Auto-Export folder"),
                    .init(name: "exportSummary", kind: .boolean, required: false, summary: "True or false writes this folder's summaries to the Auto-Export folder or not, whatever Settings says; null follows Settings"),
                ],
                handler: { args, ctx in
                    guard let store = ctx.model.watchedFoldersIfWatching else {
                        throw AutomationError.precondition("Watched Folders isn't running; open its Settings pane first")
                    }
                    guard let id = UUID(uuidString: try args.string("id")),
                          store.folders.contains(where: { $0.id == id }) else {
                        throw AutomationError.invalidArgs(field: "id", reason: "no watched folder has this id")
                    }
                    var options = store.options(for: id)
                    if let value = try args.optionalBool("autoTranscribe") { options.autoTranscribes = value }
                    if let value = try args.optionalBool("includeSubfolders") { options.includesSubfolders = value }
                    if let value = try args.optionalBool("saveToLibrary") { options.savesToLibrary = value }
                    if let ids = try args.optionalStringArray("exportPresetIDs") {
                        let known = Set(ctx.model.exportPresets.map(\.id))
                        let parsed = ids.map { UUID(uuidString: $0) }
                        guard parsed.allSatisfy({ $0.map(known.contains) == true }) else {
                            throw AutomationError.invalidArgs(field: "exportPresetIDs", reason: "every id must name an export preset")
                        }
                        options.exportPresetIDs = parsed.compactMap { $0 }
                    }
                    if let destination = try args.optionalString("exportTo") {
                        switch destination {
                        case "nextToFile": options.exportsToAutoExportFolder = false
                        case "autoExportFolder":
                            guard ctx.model.settings.autoExportFolder != nil else {
                                throw AutomationError.invalidArgs(field: "exportTo", reason: "choose an Auto-Export folder first")
                            }
                            options.exportsToAutoExportFolder = true
                        default: throw AutomationError.invalidArgs(field: "exportTo", reason: "must be nextToFile or autoExportFolder")
                        }
                    }
                    if let raw = args.rawValue("libraryFolderID") {
                        options.libraryFolderID = raw == .null
                            ? nil
                            : try Self.folderID(args, "libraryFolderID", in: ctx.model)
                    }
                    if let raw = args.rawValue("transcriptionServiceID") {
                        if raw == .null {
                            options.transcriptionServiceID = nil
                        } else {
                            let service = UUID(uuidString: try args.string("transcriptionServiceID"))
                            guard let service, ctx.model.aiServices.contains(where: { $0.id == service && $0.transcriptionService != nil }) else {
                                throw AutomationError.invalidArgs(field: "transcriptionServiceID", reason: "no AI service that transcribes has this id")
                            }
                            options.transcriptionServiceID = service
                        }
                    }
                    if let value = try args.optionalBool("exportRecording") { options.exportsRecording = value }
                    if args.rawValue("exportSummary") != nil { options.exportsSummary = try args.optionalBool("exportSummary") }
                    store.setOptions(options, for: id)
                    return .object([
                        "id": .string(id.uuidString),
                        "options": ParolaAutomationServer.watchedFolderOptionsValue(store.options(for: id)),
                    ])
                }
            ),
        ]
    }
}
