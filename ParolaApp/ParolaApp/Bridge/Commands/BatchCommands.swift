import Foundation

extension ParolaAutomationServer {
    func batchCommands() -> [AutomationCommand] {
        [
            AutomationCommand(
                name: "startBatch",
                area: .batch,
                summary: "Queues the given files the way the drop zone's Add to Queue half does: what isn't audio or video is refused with a notice, and files the library already holds are skipped unless the duplicate policy is Transcribe it again.",
                kind: .mutating,
                args: [
                    .init(name: "paths", kind: .stringArray, required: true, summary: "Absolute paths to input files"),
                ],
                asksFirst: { args, _ in .firstFile(of: "paths", in: args) },
                handler: { args, ctx in
                    try ctx.require(.batch)
                    let urls = try resolveExistingPaths(args)
                    await ctx.model.queueFiles(urls).value
                    return .object(["started": .bool(true), "count": .int(urls.count)])
                }
            ),

            AutomationCommand(
                name: "addBatchFiles",
                area: .batch,
                summary: "Adds files to the running or pending batch, through the same intake as startBatch.",
                kind: .mutating,
                args: [
                    .init(name: "paths", kind: .stringArray, required: true, summary: "Absolute paths to input files"),
                ],
                asksFirst: { args, _ in .firstFile(of: "paths", in: args) },
                handler: { args, ctx in
                    try ctx.require(.batch)
                    let urls = try resolveExistingPaths(args)
                    await ctx.model.queueFiles(urls).value
                    return .object(["added": .int(urls.count)])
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
                summary: "Returns the current batch jobs, with the running job's stage and the files each finished job exported.",
                kind: .sync,
                handler: { _, ctx in
                    .array(ctx.model.batchJobs.map { job in
                        .object([
                            "id": .string(job.id.uuidString),
                            "url": .string(job.url.path),
                            "status": .string(job.status.rawValue),
                            "progress": .double(ctx.model.batchProgress.fraction(for: job.id)),
                            "stage": job.status == .transcribing
                                ? ctx.model.batchProgress.stage(for: job.id).map { .string(Self.stageName($0)) } ?? .null
                                : .null,
                            "error": .string(job.error ?? ""),
                            "hasTranscript": .bool(job.transcript != nil || job.entryID != nil),
                            "entryID": job.entryID.map(AutomationValue.string) ?? .null,
                            "exported": .array((ctx.model.batchExports[job.id]?.written ?? []).map { .string($0.path) }),
                            "exportFailures": .array((ctx.model.batchExports[job.id]?.failedExtensions ?? []).map(AutomationValue.string)),
                        ])
                    })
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
