import Foundation
import ParolaCore

extension ParolaAutomationServer {
    private static func refusedValue(_ refused: [DroppedFiles.Refusal]) -> AutomationValue {
        .array(refused.map { .string($0.url.path) })
    }

    func batchCommands() -> [AutomationCommand] {
        [
            AutomationCommand(
                name: "startBatch",
                area: .batch,
                summary: "Queues the given files the way the drop zone's Add to Queue half does: what isn't audio or video is refused with a notice, and files the library already holds are skipped unless the duplicate policy is Transcribe it again. A language, model or export choice applies to these files alone, and they run on this Mac. Replies {started, count, refused}, `refused` being the paths it could not take.",
                kind: .mutating,
                args: [
                    .init(name: "paths", kind: .stringArray, required: true, summary: "Absolute paths to input files"),
                ] + Self.batchChoiceArgs,
                asksFirst: { args, _ in .firstFile(of: "paths", in: args) ?? .file(named: "exportDir", in: args) },
                handler: { args, ctx in
                    try ctx.require(.batch)
                    let choices = try Self.batchJobChoices(args, model: ctx.model)
                    let urls = try resolveExistingPaths(args)
                    try Self.checkExportFolder(choices)
                    let refused = await ctx.model.queueFiles(urls, choices: choices).value
                    return .object(["started": .bool(true), "count": .int(urls.count), "refused": Self.refusedValue(refused)])
                }
            ),

            AutomationCommand(
                name: "addBatchFiles",
                area: .batch,
                summary: "Adds files to the running or pending batch, through the same intake as startBatch, with the same per-file choices.",
                kind: .mutating,
                args: [
                    .init(name: "paths", kind: .stringArray, required: true, summary: "Absolute paths to input files"),
                ] + Self.batchChoiceArgs,
                asksFirst: { args, _ in .firstFile(of: "paths", in: args) ?? .file(named: "exportDir", in: args) },
                handler: { args, ctx in
                    try ctx.require(.batch)
                    let choices = try Self.batchJobChoices(args, model: ctx.model)
                    let urls = try resolveExistingPaths(args)
                    try Self.checkExportFolder(choices)
                    let refused = await ctx.model.queueFiles(urls, choices: choices).value
                    return .object(["added": .int(urls.count), "refused": Self.refusedValue(refused)])
                }
            ),

            AutomationCommand(
                name: "dropFiles",
                area: .batch,
                summary: "Routes files through the split drop zone: half 'now' transcribes, 'queue' enqueues.",
                kind: .mutating,
                args: [
                    .init(name: "paths", kind: .stringArray, required: true, summary: "Absolute paths to input files"),
                    .init(
                        name: "half",
                        kind: .string(enum: AppModel.DropHalf.allCases.map(\.rawValue)),
                        required: false,
                        summary: "Which half of the drop zone the files landed on",
                        defaultValue: .string(AppModel.DropHalf.now.rawValue)
                    ),
                    .init(
                        name: "confirmLarge",
                        kind: .boolean,
                        required: false,
                        summary: "Answer Add Files for a drop over the large-drop limit",
                        defaultValue: .bool(false)
                    ),
                    .init(name: "folderID", kind: .string(), required: false, summary: "Folder id from listFolders: a drop on that folder's sidebar row. Without it the files land as a drop on the page does"),
                ],
                asksFirst: { args, _ in .firstFile(of: "paths", in: args) },
                handler: { args, ctx in
                    let urls = try resolveExistingPaths(args)
                    let raw = (try args.optionalString("half")) ?? AppModel.DropHalf.now.rawValue
                    guard let half = AppModel.DropHalf(rawValue: raw) else {
                        throw AutomationError.invalidArgs(field: "half", reason: "unknown half: \(raw)")
                    }
                    let folder = try Self.optionalFolderID(args, "folderID", in: ctx.model)
                    await ctx.model.drop(urls, on: half, into: folder).value
                    if (try args.optionalBool("confirmLarge")) == true { ctx.model.confirmLargeDrop() }
                    return .object([
                        "half": .string(half.rawValue),
                        "count": .int(urls.count),
                        "route": .string(ctx.model.route.rawValue),
                        "awaitingConfirmation": .bool(ctx.model.pendingLargeDrop != nil),
                    ])
                }
            ),

            AutomationCommand(
                name: "resolveLargeDrop",
                area: .batch,
                summary: "Answers the prompt a drop over the large-drop limit raises: add queues the files, cancel drops them.",
                kind: .mutating,
                args: [
                    .init(name: "choice", kind: .string(enum: ["add", "cancel"]), required: true, summary: "Which button to press"),
                ],
                handler: { args, ctx in
                    guard let pending = ctx.model.pendingLargeDrop else {
                        throw AutomationError.invalidArgs(field: "choice", reason: "no large drop is waiting")
                    }
                    let choice = try args.string("choice")
                    if choice == "add" { ctx.model.confirmLargeDrop() } else { ctx.model.cancelLargeDrop() }
                    return .object(["choice": .string(choice), "count": .int(pending.count)])
                }
            ),

            AutomationCommand(
                name: "previewDropZone",
                area: .test,
                summary: "Test mode only: shapes the split drop overlay without a drag so it can be captured.",
                kind: .mutating,
                args: [
                    .init(
                        name: "payload",
                        kind: .string(enum: ["media", "subtitles", "projects", "links", "mixed", "unsupported", ""]),
                        required: false,
                        summary: "Payload kind to shape the overlay for; empty clears the preview",
                        defaultValue: .string("media")
                    ),
                    .init(name: "count", kind: .integer, required: false, summary: "How many items the payload holds", defaultValue: .int(3)),
                    .init(
                        name: "half",
                        kind: .string(enum: AppModel.DropHalf.allCases.map(\.rawValue) + [""]),
                        required: false,
                        summary: "Which half reads as hot; empty for neither",
                        defaultValue: .string("")
                    ),
                ],
                handler: { args, ctx in
                    let name = (try args.optionalString("payload")) ?? ""
                    guard !name.isEmpty else {
                        ctx.model.dropDragPayload = nil
                        ctx.model.dropHighlight = nil
                        return .object(["payload": .string("")])
                    }
                    let count = (try args.optionalInt("count")) ?? 3
                    guard let payload = DroppedFiles.kind(named: name, count: count) else {
                        throw AutomationError.invalidArgs(field: "payload", reason: "unknown payload: \(name)")
                    }
                    ctx.model.dropDragPayload = payload
                    ctx.model.dropHighlight = AppModel.DropHalf(rawValue: (try args.optionalString("half")) ?? "")
                    return .object([
                        "payload": .string(payload.name),
                        "count": .int(payload.count),
                        "half": .string(ctx.model.dropHighlight?.rawValue ?? ""),
                        "zones": .string(ctx.model.dropZonePlan.name),
                    ])
                }
            ),

            AutomationCommand(
                name: "clearBatch",
                area: .batch,
                summary: "Clears the batch job list.",
                kind: .mutating,
                handler: { _, ctx in
                    ctx.model.clearBatch()
                    return .object(["cleared": .bool(true)])
                }
            ),

            AutomationCommand(
                name: "getBatchJobs",
                area: .batch,
                summary: "Returns the current batch jobs, with the running job's stage, the choices a file was queued with, the online service its audio goes to and the files each finished job exported.",
                kind: .sync,
                handler: { _, ctx in
                    .array(ctx.model.batchJobs.map { Self.batchJobValue($0, in: ctx.model) })
                }
            ),

            AutomationCommand(
                name: "selectBatchJob",
                area: .batch,
                summary: "Selects a batch job by UUID and opens its transcript, as the job's Open button does.",
                kind: .mutating,
                args: [
                    .init(name: "id", kind: .string(), required: true, summary: "Batch job UUID"),
                ],
                handler: { args, ctx in
                    let idStr = try args.string("id")
                    guard let id = UUID(uuidString: idStr) else {
                        throw AutomationError.invalidArgs(field: "id", reason: "not a valid UUID")
                    }
                    // A job saved to the library opens its entry, and the caller reads the transcript next.
                    _ = try? await ctx.model.openBatchJobTranscript(id)?.value
                    return .object(["selected": .string(idStr)])
                }
            ),
        ]
    }
}

extension ParolaAutomationServer {
    static let batchChoiceArgs: [AutomationCommand.Argument] = [
        .init(name: "language", kind: .string(), required: false, summary: "For these files only: a language code the language picker lists, or auto (an empty string also means Auto)"),
        .init(name: "model", kind: .string(), required: false, summary: "For these files only: the id of a model installed on this Mac"),
        .init(name: "exportFormats", kind: .stringArray, required: false, summary: "For these files only: the formats to write in place of the queue's export selection; empty writes none"),
        .init(name: "exportDir", kind: .string(), required: false, summary: "For these files only: absolute path of the folder their exports go to, in place of beside each file"),
    ]

    /// Every value is checked before anything is queued, and a wrong one names what would have been taken.
    @MainActor
    static func batchJobChoices(_ args: AutomationArgs, model: AppModel) throws -> BatchJobChoices? {
        var choices = BatchJobChoices()
        if case .string(let raw)? = args.rawValue("language") {
            let code = raw == "auto" ? "" : raw
            let known = WhisperLanguages.codes.union(SupportedLanguages.codes).union(model.appleSpeechLanguageCodes ?? [])
            guard code.isEmpty || known.contains(code) else {
                throw AutomationError.invalidArgs(
                    field: "language", reason: "unknown language '\(raw)'; use auto or one of: \(known.sorted().joined(separator: ", "))"
                )
            }
            choices.language = code
        }
        if let id = try args.optionalString("model") {
            let installed = model.transcribeAgainModels.map(\.id)
            guard installed.contains(id) else {
                let allowed = installed.isEmpty ? "no model is installed on this Mac" : "installed on this Mac: \(installed.joined(separator: ", "))"
                throw AutomationError.invalidArgs(field: "model", reason: "'\(id)' is not a model installed on this Mac; \(allowed)")
            }
            choices.model = id
        }
        if let names = try args.optionalStringArray("exportFormats") {
            var formats: [ExportFormat] = []
            for name in names {
                guard let format = ExportFormat(rawValue: name) else {
                    let known = ExportFormat.allCases.map(\.rawValue).joined(separator: ", ")
                    throw AutomationError.invalidArgs(field: "exportFormats", reason: "unknown format '\(name)'; the batch export knows: \(known)")
                }
                if !formats.contains(format) { formats.append(format) }
            }
            choices.exportFormats = formats
        }
        if let path = try args.optionalString("exportDir") {
            guard path.hasPrefix("/") else {
                throw AutomationError.invalidArgs(field: "exportDir", reason: "must be an absolute path")
            }
            choices.exportFolder = URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
        }
        return choices == BatchJobChoices() ? nil : choices
    }

    /// After the question, like every look at a path the caller names; a folder that isn't there yet is made by the first export.
    static func checkExportFolder(_ choices: BatchJobChoices?) throws {
        guard let folder = choices?.exportFolder else { return }
        var isFolder: ObjCBool = false
        guard !FileManager.default.fileExists(atPath: folder.path, isDirectory: &isFolder) || isFolder.boolValue else {
            throw AutomationError.invalidArgs(field: "exportDir", reason: "\(folder.path) is a file, not a folder")
        }
    }

    @MainActor
    static func batchJobValue(_ job: BatchJob, in model: AppModel) -> AutomationValue {
        let choices = model.batchJobChoices[job.id]
        let timing = model.batchProgress.timing(for: job.id, status: job.status)
        let seconds = { (value: TimeInterval?) in value.map { AutomationValue.int(Int($0.rounded())) } ?? .null }
        let service = model.batchJobServiceName(job.id)
        return .object([
            "id": .string(job.id.uuidString),
            "url": .string(job.url.isWebLink ? job.url.absoluteString : job.url.path),
            "status": .string(job.status.rawValue),
            "progress": .double(model.batchProgress.fraction(for: job.id)),
            "stage": job.status == .transcribing
                ? model.batchProgress.stage(for: job.id).map { .string(stageName($0)) } ?? .null
                : .null,
            "error": .string(job.error ?? ""),
            "hasTranscript": .bool(job.transcript != nil || job.entryID != nil),
            "entryID": job.entryID.map(AutomationValue.string) ?? .null,
            "exported": .array((model.batchExports[job.id]?.written ?? []).map { .string($0.path) }),
            "exportFailures": .array((model.batchExports[job.id]?.failedExtensions ?? []).map(AutomationValue.string)),
            "model": job.model.map(AutomationValue.string) ?? .null,
            "service": service.map(AutomationValue.string) ?? .null,
            "online": .bool(service != nil),
            "language": choices?.language.map { .string($0.isEmpty ? "auto" : $0) } ?? .null,
            "exportFormats": choices?.exportFormats.map { .array($0.map { .string($0.rawValue) }) } ?? .null,
            "exportDir": choices?.exportFolder.map { .string($0.path) } ?? .null,
            "elapsedSeconds": seconds(timing.elapsed),
            "remainingSeconds": seconds(timing.remaining),
            "tookSeconds": seconds(timing.took),
        ])
    }
}

@MainActor
func resolveExistingPaths(_ args: AutomationArgs) throws -> [URL] {
    let paths = try args.stringArray("paths")
    guard !paths.isEmpty else {
        throw AutomationError.invalidArgs(field: "paths", reason: "must not be empty")
    }
    let urls = paths.map { URL(fileURLWithPath: $0) }
    let missing = urls.filter { !FileManager.default.fileExists(atPath: $0.path) }
    guard missing.isEmpty else {
        throw AutomationError.notFound(kind: "file", id: missing.map(\.path).joined(separator: ", "))
    }
    return urls
}
