import Foundation
import ParolaCore

extension ParolaAutomationServer {
    static func audioDeletionAsks(_ model: AppModel) -> AutomationValue {
        .object([
            "bulk": model.pendingBulkAudioDeletion.map { ask in
                .object([
                    "entryIDs": .array(ask.entryIDs.map { .string($0) }),
                    "bytes": .int(Int(ask.bytes)),
                    "skipped": .int(ask.skipped),
                    "title": .string(LibrarySelectionAlerts.audioDeletionTitle(for: ask)),
                    "message": .string(LibrarySelectionAlerts.audioDeletionMessage(for: ask)),
                ])
            } ?? .null,
            "single": model.pendingAudioDeletion.map { .string($0.entryID) } ?? .null,
        ])
    }

    static func audioRemovals(_ model: AppModel) -> AutomationValue {
        .object([
            "on": .bool(model.settings.removesTranscribedAudio),
            "asking": .bool(model.audioRemoval.askingToRemoveTranscribedAudio),
            "question": .string(model.audioRemoval.removingAudioQuestion),
            "waiting": .array(model.audioRemoval.pendingAudioRemovals.values.sorted { $0.dueAt < $1.dueAt }.map { row in
                .object([
                    "entryID": .string(row.entryID),
                    "dueAt": .double(row.dueAt.timeIntervalSince1970),
                    "audioFilename": .string(row.audioFilename),
                    "audioBytes": .int(Int(row.audioBytes)),
                ])
            }),
            "keeping": .array(model.audioRemoval.entriesKeepingAudio.sorted().map { .string($0) }),
        ])
    }

    static func trimRanges(_ value: AutomationValue?) throws -> [Range<Double>] {
        func seconds(_ value: AutomationValue) -> Double? {
            switch value {
            case .int(let int): Double(int)
            case .double(let double) where double.isFinite: double
            default: nil
            }
        }
        guard case .array(let pairs) = value, !pairs.isEmpty else {
            throw AutomationError.invalidArgs(field: "remove", reason: "expected a list of [start, end] pairs in seconds")
        }
        return try pairs.map { pair in
            guard case .array(let bounds) = pair, bounds.count == 2,
                  let start = seconds(bounds[0]), let end = seconds(bounds[1]), start >= 0, end > start
            else {
                throw AutomationError.invalidArgs(field: "remove", reason: "each part is [start, end] with 0 ≤ start < end")
            }
            return start..<end
        }
    }

    func libraryCommands() -> [AutomationCommand] {
        [
            AutomationCommand(
                name: "listEntries",
                area: .library,
                summary: "Lists library entries, optionally filtered by category. Each entry carries id, title (as stored), displayTitle (as the rows show it), category, createdAt, durationSeconds, language, modelName, aiTitle, shortSummary, folder (the folder id, or null when unfiled) and audioDeletedAt (when its audio was deleted, or null).",
                kind: .sync,
                args: [
                    .init(name: "limit", kind: .integer, required: false, summary: "Maximum entries to return", defaultValue: .int(50)),
                    .init(name: "category", kind: .string(), required: false, summary: "Filter by EntryCategory.rawValue"),
                ],
                handler: { args, ctx in
                    let limit = max(0, (try args.optionalInt("limit")) ?? 50)
                    let category = try args.optionalString("category")
                    let entries = ctx.model.libraryEntries.filter { entry in
                        guard let category, !category.isEmpty else { return true }
                        return entry.category.rawValue == category
                    }.prefix(limit)
                    return .array(entries.map { entry in
                        .object([
                            "id": .string(entry.id),
                            "title": .string(entry.title),
                            "displayTitle": .string(LibraryEntryDisplay.listTitle(for: entry, showsAITitle: ctx.model.settings.showAITitles)),
                            "category": .string(entry.category.rawValue),
                            "createdAt": .double(entry.createdAt.timeIntervalSince1970),
                            "durationSeconds": entry.durationSeconds.map { .double($0) } ?? .null,
                            "language": .string(entry.language),
                            "modelName": .string(entry.modelName),
                            "aiTitle": entry.aiTitle.map { .string($0) } ?? .null,
                            "shortSummary": entry.shortSummary.map { .string($0) } ?? .null,
                            "folder": ctx.model.libraryFolders.folderID(of: entry).map { .string($0.uuidString) } ?? .null,
                            "audioDeletedAt": entry.audioDeletedAt.map { .double($0.timeIntervalSince1970) } ?? .null,
                        ])
                    })
                }
            ),

            AutomationCommand(
                name: "generateCardMetadata",
                area: .library,
                summary: "Writes the on-device title and one-line summary for an entry. Needs the AI feature and the generation toggle unless force is set; use installMockLanguageModel in tests.",
                kind: .mutating,
                args: [
                    .init(name: "id", kind: .string(), required: true, summary: "Library entry ID"),
                    .init(
                        name: "force",
                        kind: .boolean,
                        required: false,
                        summary: "Ignore the generation toggle, the way Regenerate title and summary in the inspector does",
                        defaultValue: .bool(false)
                    ),
                ],
                handler: { args, ctx in
                    let id = try args.string("id")
                    let force = try args.optionalBool("force") ?? false
                    guard ctx.model.features.isEnabled(.ai) else {
                        return .object(["generated": .bool(false), "reason": .string("the AI feature is off")])
                    }
                    guard force || ctx.model.settings.generatesCardMetadata else {
                        return .object(["generated": .bool(false), "reason": .string("card metadata generation is off")])
                    }
                    guard !force || ctx.model.cardMetadataRuns[id] == nil else {
                        return .object(["generated": .bool(false), "reason": .string("this entry's title and summary are already being written")])
                    }
                    let loaded = try await ctx.model.library.load(id)
                    let written = force
                        ? await ctx.model.regenerateCardMetadata(for: id, transcript: loaded.document.transcript)
                        : await ctx.model.generateCardMetadata(for: id, transcript: loaded.document.transcript)
                    guard let meta = written else {
                        return .object(["generated": .bool(false), "reason": .string("generation failed or the transcript was too short")])
                    }
                    return .object([
                        "generated": .bool(true),
                        "aiTitle": .string(meta.title),
                        "shortSummary": .string(meta.summary),
                    ])
                }
            ),

            AutomationCommand(
                name: "loadEntry",
                area: .library,
                summary: "Opens a library entry the way a double-click does: into the main pane, or into its own window when the 'Always open transcripts in a new window' setting is on.",
                kind: .mutating,
                args: [
                    .init(name: "id", kind: .string(), required: true, summary: "Library entry ID"),
                ],
                followsWith: ["waitForPhase"],
                handler: { args, ctx in
                    let id = try args.string("id")
                    ctx.model.openEntryFromLibrary(id, inNewWindow: false)
                    return .object([
                        "loaded": .string(id),
                        "inNewWindow": .bool(ctx.model.settings.openEntriesInNewWindow),
                    ])
                }
            ),

            AutomationCommand(
                name: "retranscribeEntry",
                area: .library,
                summary: "Runs a library entry's own audio again into the same entry, the way the Model and Language menus in the inspector's Details do. Omitted arguments keep what the entry already carries; an empty language means Auto. Favorites, notes, summary, translation, the speaker map and the card metadata are replaced. Refused for an entry with no audio.",
                kind: .mutating,
                args: [
                    .init(name: "entryID", kind: .string(), required: true, summary: "Library entry ID"),
                    .init(name: "model", kind: .string(), required: false, summary: "Catalog model id to run instead"),
                    .init(name: "language", kind: .string(), required: false, summary: "Two-letter language code, or an empty string for Auto"),
                    .init(name: "service", kind: .string(), required: false, summary: "Test mode: id of an online service Transcribe Again offers for this entry, to send its audio there"),
                ],
                followsWith: ["waitForPhase"],
                handler: { args, ctx in
                    let id = try args.string("entryID")
                    guard let entry = ctx.model.libraryEntry(id: id) else {
                        throw AutomationError.invalidArgs(field: "entryID", reason: "no library entry with id \(id)")
                    }
                    if ctx.model.entryTrims.isBusy(id) {
                        throw AutomationError.precondition(AppModel.trimBusyNote())
                    }
                    // A re-run is a transcription, which waits for a take like any other.
                    if ctx.model.takeIsRunning {
                        throw AutomationError.precondition(IntentActionError.recordingInProgress.localizedDescription)
                    }
                    if ctx.model.selectedEntryID != id {
                        ctx.model.loadEntry(id)
                        _ = await pollUntilHolds(on: ctx.model.clock, timeoutMs: 4_000, everyMs: 25) {
                            ctx.model.selectedEntryID == id
                        }
                    }
                    guard ctx.model.selectedEntryID == id else {
                        throw AutomationError.precondition("entry \(id) could not be opened")
                    }
                    let modelName = (try args.optionalString("model")) ?? entry.modelName
                    // Read raw: optionalString folds "" into nil, and "" is how a caller asks for Auto.
                    let language: String?
                    if let requested = args.rawValue("language") {
                        if case .string(let code) = requested, !code.isEmpty { language = code } else { language = nil }
                    } else {
                        language = entry.language.isEmpty ? nil : entry.language
                    }
                    var service: UUID?
                    if let raw = try args.optionalString("service") {
                        guard ctx.model.mode == .test else { throw AutomationError.precondition("test mode only: an online service for a re-run") }
                        guard let id = UUID(uuidString: raw), ctx.model.transcribeAgainServices.contains(where: { $0.id == id }) else {
                            throw AutomationError.invalidArgs(field: "service", reason: "Transcribe Again offers no online service with this id for this entry")
                        }
                        service = id
                    }
                    ctx.model.retranscribeCurrentEntry(model: modelName, language: language, service: service)
                    if ctx.model.deferredReruns.contains(where: { $0.entryID == id }) {
                        return .object([
                            "entryID": .string(id), "model": .string(modelName), "language": language.map { .string($0) } ?? .null,
                            "waiting": .bool(true),
                        ])
                    }
                    guard let request = ctx.model.retranscribeRequest, request.entryID == id else {
                        throw AutomationError.precondition(
                            ctx.model.retranscribeUnavailableReason ?? "a re-transcription is already running"
                        )
                    }
                    return .object([
                        "entryID": .string(request.entryID),
                        "model": .string(request.modelName),
                        "language": request.language.map { .string($0) } ?? .null,
                    ])
                }
            ),

            AutomationCommand(
                name: "deleteEntry",
                area: .library,
                summary: "Soft-deletes a library entry.",
                kind: .mutating,
                args: [
                    .init(name: "id", kind: .string(), required: true, summary: "Library entry ID"),
                ],
                handler: { args, ctx in
                    let id = try args.string("id")
                    ctx.model.deleteEntry(id)
                    return .object(["deleted": .string(id)])
                }
            ),

            AutomationCommand(
                name: "deleteEntryAudio",
                area: .library,
                summary: "Deletes a library entry's audio and keeps its transcript, the way Transcript ▸ Delete Audio… does once its alert is confirmed; playback of it stops first. Refused, with the reason the menu item is dimmed for, for an entry with no audio, one not yet transcribed, or one a run or a take still uses. The audio of the copies a trim left in Recently Deleted goes too. Cannot be undone, so it asks first.",
                kind: .mutating,
                args: [
                    .init(name: "id", kind: .string(), required: true, summary: "Library entry ID"),
                ],
                asksFirst: { args, model in
                    guard let id = try? args.string("id"), let entry = model.libraryEntry(id: id), model.audioDeletionBlocker(for: id) == nil else { return nil }
                    return .deletion(.audio(title: LibraryEntryDisplay.title(for: entry)))
                },
                handler: { args, ctx in
                    let id = try args.string("id")
                    guard ctx.model.libraryEntry(id: id) != nil else {
                        throw AutomationError.invalidArgs(field: "id", reason: "no library entry with id \(id)")
                    }
                    if let reason = ctx.model.audioDeletionBlocker(for: id) { throw AutomationError.precondition(reason) }
                    guard await ctx.model.deleteAudio(of: id) else {
                        throw AutomationError.precondition(ctx.model.nonFatalWarning ?? "the audio was not deleted")
                    }
                    return .object([
                        "entryID": .string(id),
                        "audioDeletedAt": ctx.model.libraryEntry(id: id)?.audioDeletedAt.map { .double($0.timeIntervalSince1970) } ?? .null,
                    ])
                }
            ),

            AutomationCommand(
                name: "trimEntry",
                area: .library,
                summary: "Cuts parts out of a library entry's recording, the way Trim Audio… does once Trim is pressed. `remove` lists [start, end] pairs in seconds of the recording as it is; a pair that reaches the end runs to the end of the file. The entry as it was moves to Recently Deleted, and playback of it stops first. For a recording with video the picture is encoded again, which takes minutes for a long one. Replies {entryID, originalEntryID, duration, removedSeconds, droppedSegments, droppedFlags}. Refused, with the reason the menu item is dimmed for or the trim stopped for, for an entry with no audio, a hand-picked track, unreadable parts, a picture the trim can't write back as it was, a library disk that can't clone when there is video, or one a run or a take still uses.",
                kind: .mutating,
                args: [
                    .init(name: "id", kind: .string(), required: true, summary: "Library entry ID"),
                    .init(name: "remove", kind: .any, required: true, summary: "The parts to cut, as [[start, end], …] in seconds"),
                ],
                handler: { args, ctx in
                    let id = try args.string("id")
                    guard ctx.model.libraryEntry(id: id) != nil else {
                        throw AutomationError.invalidArgs(field: "id", reason: "no library entry with id \(id)")
                    }
                    let ranges = try Self.trimRanges(args.rawValue("remove"))
                    let outcome: LibraryStore.TrimOutcome
                    do {
                        outcome = try await ctx.model.trimAudio(of: id, removing: ranges)
                    } catch let notDone as TrimNotDone {
                        throw AutomationError.precondition(notDone.reason)
                    }
                    return .object([
                        "entryID": .string(id),
                        "originalEntryID": .string(outcome.original.id),
                        "duration": .double(outcome.entry.durationSeconds ?? 0),
                        "removedSeconds": .double(outcome.plan.removedSeconds),
                        "droppedSegments": .array(outcome.droppedSegments.sorted().map { .int($0) }),
                        "droppedFlags": .int(outcome.droppedFlags),
                    ])
                }
            ),

            AutomationCommand(
                name: "restoreTrimmedOriginal",
                area: .library,
                summary: "Puts a trimmed entry's recording back as it was before the trim, the way Restore Original under its title does once its alert is confirmed; the trimmed version moves to Recently Deleted. Replies {entryID, duration}. PRECONDITION when the original is no longer in Recently Deleted or the entry is busy.",
                kind: .mutating,
                args: [
                    .init(name: "id", kind: .string(), required: true, summary: "Library entry ID"),
                ],
                handler: { args, ctx in
                    let id = try args.string("id")
                    guard ctx.model.libraryEntry(id: id) != nil else {
                        throw AutomationError.invalidArgs(field: "id", reason: "no library entry with id \(id)")
                    }
                    guard await ctx.model.restoreOriginal(of: id) else {
                        throw AutomationError.precondition(ctx.model.nonFatalWarning ?? "the original was not restored")
                    }
                    return .object([
                        "entryID": .string(id),
                        "duration": .double(ctx.model.libraryEntry(id: id)?.durationSeconds ?? 0),
                    ])
                }
            ),

            AutomationCommand(
                name: "openTrimSheet",
                area: .test,
                summary: "Test mode: opens Trim Audio… on an entry, as the Transcript menu does, or Cut from Recording… with `lines` (segment ids) as the selection bar does. Replies {open}, the entry id the sheet is open on. PRECONDITION, with the reason the menu item is dimmed for, when the entry can't be trimmed.",
                kind: .mutating,
                args: [
                    .init(name: "id", kind: .string(), required: true, summary: "Library entry ID"),
                    .init(name: "lines", kind: .any, required: false, summary: "Segment ids to cut, as [id, …]"),
                ],
                handler: { args, ctx in
                    let id = try args.string("id")
                    if let reason = ctx.model.trimBlocker(for: id) { throw AutomationError.precondition(reason) }
                    var lines: Set<TranscriptSegment.ID> = []
                    if case .array(let items)? = args.rawValue("lines") {
                        for item in items {
                            guard case .int(let line) = item else {
                                throw AutomationError.invalidArgs(field: "lines", reason: "expected segment ids")
                            }
                            lines.insert(line)
                        }
                    }
                    ctx.model.openTrimSheet(for: id, cuttingLines: lines)
                    return .object(["open": ctx.model.entryTrims.sheet.map { .string($0.entryID) } ?? .null])
                }
            ),

            AutomationCommand(
                name: "detectSpeakersAgain",
                area: .test,
                summary: "Test mode: Transcript ▸ Detect Speakers Again on the open transcript with `count` speakers (Auto without it), as the sheet's Detect does. Replies {started, available}: available is whether the menu item is enabled now, started whether a detection began.",
                kind: .mutating,
                args: [
                    .init(name: "count", kind: .integer, required: false, summary: "Number of speakers, 2 to 8"),
                ],
                handler: { args, ctx in
                    let available = ctx.model.canDetectSpeakersAgain
                    ctx.model.detectSpeakersAgain(count: try args.optionalInt("count"))
                    return .object(["started": .bool(available && ctx.model.isDetectingSpeakers), "available": .bool(available)])
                }
            ),

            AutomationCommand(
                name: "closeTrimSheet",
                area: .test,
                summary: "Test mode: closes Trim Audio… as Cancel does, stopping a trim it started. Replies {open}, null once closed.",
                kind: .mutating,
                handler: { _, ctx in
                    ctx.model.closeTrimSheet()
                    return .object(["open": ctx.model.entryTrims.sheet.map { .string($0.entryID) } ?? .null])
                }
            ),

            AutomationCommand(
                name: "askToDeleteEntriesAudio",
                area: .test,
                summary: "Test mode: Delete Audio… from the row menu of a selection: several entries raise one alert for those whose audio can go, with the bytes it frees, and one entry raises the single alert. Replies {bulk, single}: bulk is {entryIDs, bytes, skipped, title, message} while that alert is up, single the entry id of the single alert.",
                kind: .mutating,
                args: [
                    .init(name: "ids", kind: .stringArray, required: true, summary: "The selected library entry ids, in order"),
                ],
                handler: { args, ctx in
                    await ctx.model.askToDeleteAudio(ofEntries: try args.stringArray("ids"))
                    return Self.audioDeletionAsks(ctx.model)
                }
            ),

            AutomationCommand(
                name: "answerBulkAudioDeletion",
                area: .test,
                summary: "Test mode: presses Delete Audio or Cancel on the alert askToDeleteEntriesAudio raised for several entries, and waits for the deletes. Replies {answered, notice}; answered is false when no such alert is up.",
                kind: .mutating,
                args: [
                    .init(name: "choice", kind: .string(enum: ["delete", "cancel"]), required: true, summary: "The button to press"),
                ],
                handler: { args, ctx in
                    guard let ask = ctx.model.pendingBulkAudioDeletion else {
                        return .object(["answered": .bool(false), "notice": .null])
                    }
                    ctx.model.pendingBulkAudioDeletion = nil
                    if try args.string("choice") == "delete" { await ctx.model.deleteAudio(ofEntries: ask.entryIDs) }
                    return .object([
                        "answered": .bool(true),
                        "notice": ParolaAutomationServer.exportNoticeState(ctx.model.exportNotice),
                    ])
                }
            ),

            AutomationCommand(
                name: "setKeepOnlyTranscript",
                area: .test,
                summary: "Test mode: flips Settings ▸ General ▸ Keep only the transcript as its switch does: off at once, dropping every waiting removal; on only once its question is answered with answerKeepOnlyTranscript. Replies getAudioRemovals' state.",
                kind: .mutating,
                args: [
                    .init(name: "on", kind: .boolean, required: true, summary: "The switch's new position"),
                ],
                handler: { args, ctx in
                    ctx.model.audioRemoval.setRemovesTranscribedAudio(try args.bool("on"))
                    return Self.audioRemovals(ctx.model)
                }
            ),

            AutomationCommand(
                name: "answerKeepOnlyTranscript",
                area: .test,
                summary: "Test mode: presses Delete Audio After a Day or Cancel on the question setKeepOnlyTranscript raised. Replies {answered, audioRemovals}; answered is false when no question is up.",
                kind: .mutating,
                args: [
                    .init(name: "choice", kind: .string(enum: ["confirm", "cancel"]), required: true, summary: "The button to press"),
                ],
                handler: { args, ctx in
                    guard ctx.model.audioRemoval.askingToRemoveTranscribedAudio else {
                        return .object(["answered": .bool(false), "audioRemovals": Self.audioRemovals(ctx.model)])
                    }
                    if try args.string("choice") == "confirm" {
                        ctx.model.audioRemoval.confirmRemovingTranscribedAudio()
                    } else {
                        ctx.model.audioRemoval.askingToRemoveTranscribedAudio = false
                    }
                    return .object(["answered": .bool(true), "audioRemovals": Self.audioRemovals(ctx.model)])
                }
            ),

            AutomationCommand(
                name: "getAudioRemovals",
                area: .test,
                summary: "Test mode: Keep only the transcript's state: {on, asking, question, waiting, keeping}. waiting lists each audio due to go, {entryID, dueAt (seconds since 1970), audioFilename, audioBytes}; keeping the entries whose audio stays for good this launch.",
                kind: .sync,
                handler: { _, ctx in Self.audioRemovals(ctx.model) }
            ),

            AutomationCommand(
                name: "keepEntryAudio",
                area: .test,
                summary: "Test mode: presses Keep Audio in an entry's Details while its audio waits to be deleted. Replies getAudioRemovals' state.",
                kind: .mutating,
                args: [
                    .init(name: "entryID", kind: .string(), required: true, summary: "Library entry ID"),
                ],
                handler: { args, ctx in
                    ctx.model.audioRemoval.setKeepsAudio(true, for: [try args.string("entryID")])
                    return Self.audioRemovals(ctx.model)
                }
            ),

            AutomationCommand(
                name: "sweepAudioRemovals",
                area: .test,
                summary: "Test mode: runs the look the launch and the hourly timer take at the audio waiting to be deleted, as if aheadSeconds more had passed on the wall clock (the timer only runs in a normal launch). Replies getAudioRemovals' state.",
                kind: .mutating,
                args: [
                    .init(name: "aheadSeconds", kind: .double, required: false, summary: "How far past now the look happens", defaultValue: .double(0)),
                ],
                handler: { args, ctx in
                    let ahead = try args.optionalDouble("aheadSeconds") ?? 0
                    await ctx.model.audioRemoval.sweepAudioRemovals(lookingAhead: ahead)
                    return Self.audioRemovals(ctx.model)
                }
            ),

            AutomationCommand(
                name: "goHome",
                area: .library,
                summary: "Shows the Library page: clears the category and person filters and any search, and unloads any transcript, replying once the list is back.",
                kind: .mutating,
                handler: { _, ctx in
                    ctx.model.goHome()
                    await ctx.model.awaitTranscriptClose()
                    return .object(["route": .string(ctx.model.route.rawValue)])
                }
            ),

            AutomationCommand(
                name: "goBack",
                area: .library,
                summary: "Follows the transcript toolbar's Back button: unloads the transcript and restores the list it was opened from, replying once that list is back.",
                kind: .mutating,
                handler: { _, ctx in
                    let origin = ctx.model.transcriptOrigin?.bridgeName ?? ""
                    ctx.model.returnToOrigin()
                    await ctx.model.awaitTranscriptClose()
                    return .object([
                        "origin": .string(origin),
                        "route": .string(ctx.model.route.rawValue),
                        "libraryFilter": .string(ctx.model.libraryFilter?.rawValue ?? ""),
                        "folderFilter": ctx.model.folderFilter.map { .string($0.uuidString) } ?? .null,
                        "libraryBrowsingAll": .bool(ctx.model.isBrowsingWholeLibrary),
                    ])
                }
            ),

            AutomationCommand(
                name: "listShortcuts",
                area: .library,
                summary: "Lists the shortcut buttons the sidebar tiles and the Library row share, in order, with where they show now: id, kind, title, help, available (can run now), plus inSidebar, libraryPage, showsInSidebar, showsOnLibraryPage and collapsed.",
                kind: .sync,
                handler: { _, ctx in
                    let store = ctx.model.shortcuts
                    let sidebarVisible = ctx.model.mainSidebar.visibility != .detailOnly
                    return .object([
                        "items": .array(store.items.map { shortcut in
                            let name = shortcut.displayName(in: ctx.model)
                            return .object([
                                "id": .string(shortcut.id),
                                "kind": .string(shortcut.kind.rawValue),
                                "bundleID": shortcut.bundleID.map { .string($0) } ?? .null,
                                "title": .string(shortcut.title(appName: name)),
                                "help": .string(shortcut.help(appName: name)),
                                "available": .bool(ctx.model.isAvailable(shortcut)),
                            ])
                        }),
                        "inSidebar": .bool(store.inSidebar),
                        "libraryPage": .string(store.libraryPage.rawValue),
                        "showsInSidebar": .bool(store.showsInSidebar),
                        "showsOnLibraryPage": .bool(store.showsOnLibraryPage(sidebarVisible: sidebarVisible)),
                        "sidebarVisible": .bool(sidebarVisible),
                        "collapsed": store.collapsedChoice.map { .bool($0) } ?? .null,
                        "meetingApps": .array(store.meetingApps.map { .string($0.id) }),
                    ])
                }
            ),

            AutomationCommand(
                name: "runShortcut",
                area: .library,
                summary: "Presses a shortcut button by the id listShortcuts reports, the way a click does. Replies {ran} (false when it can't run now) and the phase.",
                kind: .mutating,
                args: [
                    .init(name: "id", kind: .string(), required: true, summary: "Shortcut id, from listShortcuts"),
                ],
                asksFirst: { args, model in
                    guard let id = try? args.string("id"),
                          let shortcut = model.shortcuts.items.first(where: { $0.id == id })
                    else { return nil }
                    if shortcut.startsRecording { return .audio }
                    return shortcut.kind == .liveCaptions && model.liveCaptions?.isActive != true ? .audio : nil
                },
                handler: { args, ctx in
                    let id = try args.string("id")
                    guard let shortcut = ctx.model.shortcuts.items.first(where: { $0.id == id }) else {
                        throw AutomationError.invalidArgs(field: "id", reason: "no shortcut with that id")
                    }
                    let available = ctx.model.isAvailable(shortcut)
                    ctx.model.run(shortcut)
                    return .object(["ran": .bool(available), "phase": .string(ParolaAutomationServer.phaseName(for: ctx.model))])
                }
            ),

            AutomationCommand(
                name: "setShortcuts",
                area: .test,
                summary: "Test mode: sets where the shortcuts show (inSidebar, libraryPage = never, whenSidebarHidden or always, collapsed for the sidebar section) and, with ids, the list itself (kinds such as microphone, or app.<bundleID>).",
                kind: .mutating,
                args: [
                    .init(name: "inSidebar", kind: .boolean, required: false, summary: "Show the sidebar tiles"),
                    .init(name: "libraryPage", kind: .string(enum: LibraryPageShortcuts.allCases.map(\.rawValue)), required: false, summary: "Where the Library page shows the row"),
                    .init(name: "collapsed", kind: .boolean, required: false, summary: "Collapse the sidebar section"),
                    .init(name: "ids", kind: .stringArray, required: false, summary: "Replace the list"),
                ],
                handler: { args, ctx in
                    let store = ctx.model.shortcuts
                    if let shown = try args.optionalBool("inSidebar") { store.setInSidebar(shown) }
                    if let raw = try args.optionalString("libraryPage"), let placement = LibraryPageShortcuts(rawValue: raw) {
                        store.setLibraryPage(placement)
                    }
                    if let collapsed = try args.optionalBool("collapsed") { store.setCollapsed(collapsed) }
                    if let ids = try args.optionalStringArray("ids") {
                        store.replace(with: ids.compactMap(LibraryShortcut.fromID))
                    }
                    return .object(["items": .array(store.items.map { .string($0.id) })])
                }
            ),

            AutomationCommand(
                name: "search",
                area: .library,
                summary: "Searches the library and waits up to 2s for results to land.",
                kind: .mutating,
                args: [
                    .init(name: "query", kind: .string(), required: true, summary: "Search query"),
                    .init(name: "limit", kind: .integer, required: false, summary: "Max results", defaultValue: .int(20)),
                ],
                handler: { args, ctx in
                    let query = try args.string("query")
                    // This command measures what the sidebar does, which never clears the results first; the version tells it when the query landed.
                    let baseline = ctx.model.searchResultsVersion
                    ctx.model.search(query)
                    _ = await pollUntilHolds(on: ctx.model.clock, timeoutMs: 2_000) {
                        ctx.model.searchResultsVersion != baseline
                    }
                    let results = ctx.model.searchResults ?? []
                    let limit = max(0, (try args.optionalInt("limit")) ?? 20)
                    return .array(results.prefix(limit).map { e in
                        .object([
                            "id": .string(e.id),
                            "title": .string(e.title),
                            "category": .string(e.category.rawValue),
                        ])
                    })
                }
            ),

            AutomationCommand(
                name: "getDuplicateImport",
                area: .library,
                summary: "Reports the \"Already in your library\" sheet: whether it is open, which entry it matched, and how many files the last batch import skipped as duplicates.",
                kind: .sync,
                handler: { _, ctx in
                    let pending = ctx.model.duplicateImport
                    return .object([
                        "open": .bool(pending != nil),
                        "entryID": pending.map { .string($0.entryID) } ?? .null,
                        "entryTitle": pending.map { .string($0.entryTitle) } ?? .null,
                        "modelName": pending.map { .string($0.modelName) } ?? .null,
                        "createdAt": pending.map { .double($0.createdAt.timeIntervalSince1970) } ?? .null,
                        "durationSeconds": pending?.durationSeconds.map { .double($0) } ?? .null,
                        "file": pending.map { .string($0.fileURL.path) } ?? .null,
                        "batchDuplicatesSkipped": .int(ctx.model.batchDuplicatesSkipped),
                        "batchRepeatsSkipped": .int(ctx.model.batchRepeatsSkipped),
                        "batchNotice": ctx.model.batchDuplicateNotice.map { .string($0) } ?? .null,
                    ])
                }
            ),

            AutomationCommand(
                name: "resolveDuplicateImport",
                area: .library,
                summary: "Presses one of the duplicate sheet's buttons: openExisting, transcribeAgain or dismiss (Cancel). With remember: true the choice becomes the duplicateImportPolicy setting, the way the sheet's checkbox does.",
                kind: .mutating,
                args: [
                    .init(
                        name: "choice",
                        kind: .string(enum: ["openExisting", "transcribeAgain", "dismiss"]),
                        required: true,
                        summary: "Which button to press"
                    ),
                    .init(name: "remember", kind: .boolean, required: false, summary: "Tick \"Remember this choice\" before pressing", defaultValue: .bool(false)),
                ],
                followsWith: ["waitForPhase"],
                handler: { args, ctx in
                    guard ctx.model.duplicateImport != nil else {
                        throw AutomationError.invalidArgs(field: "choice", reason: "no duplicate sheet is open")
                    }
                    let choice = try args.string("choice")
                    let remember = (try args.optionalBool("remember")) ?? false
                    switch choice {
                    case "openExisting": ctx.model.openExistingDuplicate(remembering: remember)
                    case "transcribeAgain": ctx.model.transcribeDuplicateAgain(remembering: remember)
                    default: ctx.model.dismissDuplicateImport()
                    }
                    return .object([
                        "choice": .string(choice),
                        "duplicateImportPolicy": .string(ctx.model.settings.duplicateImportPolicy.rawValue),
                    ])
                }
            ),

            AutomationCommand(
                name: "restoreEntry",
                area: .library,
                summary: "Restores a soft-deleted entry.",
                kind: .mutating,
                args: [
                    .init(name: "id", kind: .string(), required: true, summary: "Library entry ID"),
                ],
                handler: { args, ctx in
                    let id = try args.string("id")
                    ctx.model.restoreEntry(id)
                    return .object(["restored": .string(id)])
                }
            ),

            AutomationCommand(
                name: "purgeEntry",
                area: .library,
                summary: "Permanently removes an entry that is in Recently Deleted, and asks first. Refused for any other entry.",
                kind: .mutating,
                args: [
                    .init(name: "id", kind: .string(), required: true, summary: "Library entry ID"),
                ],
                asksFirst: { args, model in
                    // Asked whatever the lists say: the store may know more than they do yet.
                    guard let id = try? args.string("id") else { return nil }
                    let entry = model.deletedEntries.first { $0.id == id } ?? model.libraryEntry(id: id)
                    return .deletion(.recording(title: entry.map { LibraryEntryDisplay.title(for: $0) } ?? id))
                },
                handler: { args, ctx in
                    let id = try args.string("id")
                    do {
                        try await ctx.model.purgeEntry(id).value
                    } catch LibraryStore.LibraryError.notFound(_) {
                        throw AutomationError.notFound(kind: "entry", id: id)
                    } catch {
                        throw AutomationError.precondition(FailureText.message(for: error))
                    }
                    return .object(["purged": .string(id)])
                }
            ),

            AutomationCommand(
                name: "listDeletedEntries",
                area: .library,
                summary: "Lists soft-deleted entries (trash).",
                kind: .sync,
                args: [
                    .init(name: "limit", kind: .integer, required: false, summary: "Max entries", defaultValue: .int(50)),
                ],
                handler: { args, ctx in
                    let limit = max(0, (try args.optionalInt("limit")) ?? 50)
                    return .array(ctx.model.deletedEntries.prefix(limit).map { e in
                        .object([
                            "id": .string(e.id),
                            "title": .string(e.title),
                            "category": .string(e.category.rawValue),
                            "createdAt": .double(e.createdAt.timeIntervalSince1970),
                            "deletedAt": .double(e.deletedAt?.timeIntervalSince1970 ?? 0),
                        ])
                    })
                }
            ),

            AutomationCommand(
                name: "setSegmentFavorite",
                area: .library,
                summary: "Sets whether a segment of the current transcript is a favorite.",
                kind: .mutating,
                args: [
                    .init(name: "segmentID", kind: .integer, required: true, summary: "Segment id within the current transcript"),
                    .init(name: "isFavorite", kind: .boolean, required: true, summary: "Favorite state to set"),
                ],
                handler: { args, ctx in
                    let segmentID = try args.int("segmentID")
                    let isFavorite = try args.bool("isFavorite")
                    guard let applied = try await ctx.model.setSegmentFavorite(segmentID, isFavorite: isFavorite) else {
                        return .object(["applied": .bool(false), "reason": .string("no entry selected")])
                    }
                    return .object([
                        "applied": .bool(true),
                        "segmentID": .int(segmentID),
                        "isFavorite": .bool(applied),
                    ])
                }
            ),

            AutomationCommand(
                name: "summarizeLatestEntry",
                area: .library,
                summary: "Runs the summarize prompt on the most recent library entry.",
                kind: .mutating,
                args: [
                    .init(name: "options", kind: .object, required: false, summary: "SummaryOptions fields to override, merged over the saved options"),
                ],
                handler: { args, ctx in
                    try ctx.require(.ai)
                    let options: SummaryOptions? = try args.contains("options")
                        ? ctx.model.mergedSummaryOptions(overriding: try args.object("options"))
                        : nil
                    ctx.model.summarizeLatestEntry(options: options)
                    return .object(["started": .bool(true)])
                }
            ),

            AutomationCommand(
                name: "setSummaryOptions",
                area: .library,
                summary: "Merges the given fields over the saved summary options and persists the result.",
                kind: .mutating,
                args: [
                    .init(name: "options", kind: .object, required: true, summary: "SummaryOptions fields to merge over the saved options"),
                ],
                handler: { args, ctx in
                    let merged = try ctx.model.mergedSummaryOptions(overriding: try args.object("options"))
                    ctx.model.setSummaryOptions(merged)
                    return .object(["summaryOptions": ParolaAutomationServer.encode(ctx.model.settings.summaryOptions)])
                }
            ),

            AutomationCommand(
                name: "setTranscriptPaneMode",
                area: .library,
                summary: "Switches the transcript column between Transcript, Summary, Chat and Notes.",
                kind: .mutating,
                args: [
                    .init(
                        name: "mode",
                        kind: .string(enum: AppModel.TranscriptPaneMode.allCases.map(\.rawValue)),
                        required: true,
                        summary: "transcript, summary, chat or notes"
                    ),
                ],
                handler: { args, ctx in
                    let raw = try args.string("mode")
                    guard let mode = AppModel.TranscriptPaneMode(rawValue: raw) else {
                        throw AutomationError.invalidArgs(field: "mode", reason: "unknown mode: \(raw)")
                    }
                    ctx.model.setTranscriptPaneMode(mode)
                    return .object(["mode": .string(ctx.model.transcriptPaneMode.rawValue)])
                }
            ),
        ]
    }
}
