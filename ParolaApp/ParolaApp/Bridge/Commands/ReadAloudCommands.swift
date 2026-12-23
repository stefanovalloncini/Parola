import AppKit
import Foundation
import MediaPlayer
import ParolaCore
import ParolaSpeech

extension ParolaAutomationServer {
    static let appWindowScenes = [
        "about": AboutWindowScene.id, "acknowledgements": AcknowledgementsWindowScene.id, "miniPlayer": "mini-player",
    ]

    func readAloudCommands() -> [AutomationCommand] {
        [
            AutomationCommand(
                name: "readAloud",
                area: .readAloud,
                summary: "Starts reading an entry aloud, replacing any reading. Replies {started: true}, or {started: false, reason}: blocked (with blockedReason, while a take, dictation or live captions block reading), noTranscript, unknownEntry, nothingToRead, needsVoice, noVoice or introduction (the introduction is showing).",
                kind: .mutating,
                args: [
                    .init(name: "source", kind: .string(enum: ["transcript", "summary", "translation"]), required: false, summary: "What to read", defaultValue: .string("transcript")),
                    .init(name: "entryID", kind: .string(), required: false, summary: "Entry to read; omitted reads the open one"),
                    .init(name: "fromSegment", kind: .integer, required: false, summary: "Segment id to start from (transcript only)"),
                ],
                followsWith: ["waitForReadingState"],
                handler: { args, ctx in
                    let kind: ReadAloudRequest.Kind
                    switch (try args.optionalString("source")) ?? "transcript" {
                    case "summary": kind = .summary
                    case "translation": kind = .translation
                    default: kind = .transcript
                    }
                    let request = ReadAloudRequest(
                        kind: kind, entryID: try args.optionalString("entryID"), fromSegment: try args.optionalInt("fromSegment")
                    )
                    return ParolaAutomationServer.refusalReply(await ctx.model.readAloud(request))
                }
            ),

            AutomationCommand(
                name: "pauseReading",
                area: .readAloud,
                summary: "Pauses the reading as the Pause button does. Replies {state} with the state after.",
                kind: .mutating,
                handler: { _, ctx in
                    await ctx.model.pauseReading()
                    return .object(["state": .string(ctx.model.readAloud.state.name)])
                }
            ),

            AutomationCommand(
                name: "resumeReading",
                area: .readAloud,
                summary: "Resumes a paused reading. Replies {resumed: true, state}, or {resumed: false, reason, state}: blocked (with blockedReason, while a take, dictation or live captions block reading) or nothingToResume (idle, preparing, reading or failed).",
                kind: .mutating,
                handler: { _, ctx in
                    let refusal = await ctx.model.resumeReading()
                    var reply = ParolaAutomationServer.refusalReply(refusal, key: "resumed")
                    if case .object(var fields) = reply {
                        fields["state"] = .string(ctx.model.readAloud.state.name)
                        reply = .object(fields)
                    }
                    return reply
                }
            ),

            AutomationCommand(
                name: "skipReading",
                area: .readAloud,
                summary: "Skips to the next sentence (by 1) or goes back (by -1); going back restarts the sentence once more than 1.5 s of it has played.",
                kind: .mutating,
                args: [
                    .init(name: "by", kind: .integer, required: true, summary: "1 or -1"),
                ],
                handler: { args, ctx in
                    let by = try args.int("by")
                    guard by == 1 || by == -1 else {
                        throw AutomationError.invalidArgs(field: "by", reason: "must be 1 or -1")
                    }
                    await ctx.model.skipReading(by: by)
                    return .object(["state": .string(ctx.model.readAloud.state.name)])
                }
            ),

            AutomationCommand(
                name: "setReadingSpeed",
                area: .readAloud,
                summary: "Sets the reading speed: 0.75, 1, 1.25, 1.5 or 2. Saved as the readAloudRate setting.",
                kind: .mutating,
                args: [
                    .init(name: "rate", kind: .double, required: true, summary: "One of 0.75, 1, 1.25, 1.5, 2"),
                ],
                handler: { args, ctx in
                    let rate = try args.double("rate")
                    guard ReadAloudController.speeds.contains(rate) else {
                        throw AutomationError.invalidArgs(field: "rate", reason: "must be one of 0.75, 1, 1.25, 1.5, 2")
                    }
                    ctx.model.setReadingSpeed(rate)
                    return .object(["speed": .double(ctx.model.readAloud.speed)])
                }
            ),

            AutomationCommand(
                name: "stopReading",
                area: .readAloud,
                summary: "Stops the reading and clears it.",
                kind: .mutating,
                handler: { _, ctx in
                    await ctx.model.stopReading()
                    return .object(["stopped": .bool(true)])
                }
            ),

            AutomationCommand(
                name: "waitForReadingState",
                area: .readAloud,
                summary: "Resolves once the reading reaches the named state. For paused, pausedBy narrows it to one reason.",
                kind: .waiter,
                args: [
                    .init(name: "state", kind: .string(enum: ["idle", "preparing", "reading", "paused", "waiting", "failed", "noVoice"]), required: true, summary: "Target state"),
                    .init(name: "pausedBy", kind: .string(enum: ReadAloudController.PauseReason.allCases.map(\.rawValue)), required: false, summary: "With paused: the reason"),
                    .init(name: "unitIndex", kind: .integer, required: false, summary: "Also wait for the reading to be at least this far"),
                    .init(name: "timeoutMs", kind: .integer, required: false, summary: "Timeout in ms", defaultValue: .int(10_000)),
                ],
                handler: { args, ctx in
                    let target = try args.string("state")
                    let reason = try args.optionalString("pausedBy")
                    let unit = try args.optionalInt("unitIndex")
                    let timeoutMs = (try args.optionalInt("timeoutMs")) ?? 10_000
                    let controller = ctx.model.readAloud
                    return await waitForCondition(
                        ctx: ctx,
                        timeoutMs: timeoutMs,
                        observed: { ParolaAutomationServer.readingFields(ctx.model) },
                        predicate: {
                            controller.state.name == target
                                && (reason == nil || controller.state.pauseReason?.rawValue == reason)
                                && (unit == nil || (controller.item?.unitIndex ?? -1) >= unit!)
                        },
                        successFields: { ["readAloud": ParolaAutomationServer.readAloudState(ctx.model)] }
                    )
                }
            ),

            AutomationCommand(
                name: "scrollTranscript",
                area: .test,
                summary: "Test mode: scrolls the open transcript to its top or bottom. asUser: true counts as a user scroll (the reading stops following and the Back to reading pill shows); otherwise it is a scroll the app makes itself. Replies {requested}.",
                kind: .mutating,
                args: [
                    .init(name: "to", kind: .string(enum: ["top", "bottom"]), required: true, summary: "Where to scroll"),
                    .init(name: "asUser", kind: .boolean, required: false, summary: "Count it as a user scroll", defaultValue: .bool(false)),
                ],
                handler: { args, ctx in
                    let destination: ReadAloudController.ScrollRequest.Destination = try args.string("to") == "top" ? .top : .bottom
                    let asUser = (try args.optionalBool("asUser")) ?? false
                    ctx.model.readAloud.requestScroll(to: destination, asUser: asUser)
                    return .object(["requested": .bool(true), "asUser": .bool(asUser)])
                }
            ),

            AutomationCommand(
                name: "listVoices",
                area: .readAloud,
                summary: "Lists the voices that read a language: apple:auto first, then each installed Apple voice in ranking order, with the voice's VoiceID, name, quality and whether it can read aloud. Also replies the language's saved voice.",
                kind: .sync,
                args: [
                    .init(name: "language", kind: .string(), required: true, summary: "Language code, e.g. it or en-GB"),
                ],
                handler: { args, ctx in
                    ParolaAutomationServer.voiceList(for: try args.string("language"), model: ctx.model)
                }
            ),

            AutomationCommand(
                name: "chooseVoice",
                area: .readAloud,
                summary: "Saves a voice for a language, as Use does in the chooser; when the chooser is open for that language, it also starts the parked reading. A reading in progress in that language switches to the voice at the next sentence, and a failed one retries from its failed sentence with it. Replies {saved: true, voiceID}, or {saved: false, reason: voiceUnavailable} for a voice that isn't installed for the language.",
                kind: .mutating,
                args: [
                    .init(name: "language", kind: .string(), required: true, summary: "Language code"),
                    .init(name: "voiceID", kind: .string(), required: true, summary: "A VoiceID from listVoices"),
                ],
                followsWith: ["waitForReadingState"],
                handler: { args, ctx in
                    let language = try args.string("language")
                    let raw = try args.string("voiceID")
                    guard let voice = VoiceID(rawValue: raw) else {
                        throw AutomationError.invalidArgs(field: "voiceID", reason: "not a VoiceID: \(raw)")
                    }
                    guard ReadAloudVoices.isUsable(voice, for: language, in: ctx.model.readAloud.appleInventory) else {
                        return .object(["saved": .bool(false), "reason": .string("voiceUnavailable"), "voiceID": .string(raw)])
                    }
                    await ctx.model.chooseVoice(voice, for: language)
                    return .object(["saved": .bool(true), "voiceID": .string(raw)])
                }
            ),

            AutomationCommand(
                name: "previewVoice",
                area: .readAloud,
                summary: "Plays the sample sentence in a voice, pausing any reading as the chooser's Preview does. Replies {started} or {started: false, reason: blocked}.",
                kind: .mutating,
                args: [
                    .init(name: "voiceID", kind: .string(), required: true, summary: "A VoiceID from listVoices"),
                    .init(name: "language", kind: .string(), required: false, summary: "Sample language; defaults to the open chooser's or the reading's"),
                ],
                handler: { args, ctx in
                    let raw = try args.string("voiceID")
                    guard let voice = VoiceID(rawValue: raw) else {
                        throw AutomationError.invalidArgs(field: "voiceID", reason: "not a VoiceID: \(raw)")
                    }
                    let controller = ctx.model.readAloud
                    let language = try args.optionalString("language")
                        ?? controller.voicePrompt?.language ?? controller.item?.language ?? "en"
                    if let blocked = ctx.model.readingBlockedReason {
                        return .object(["started": .bool(false), "reason": .string("blocked"), "blockedReason": .string(blocked.rawValue)])
                    }
                    let started = await ctx.model.previewVoice(voice, language: language)
                    return .object(["started": .bool(started)])
                }
            ),

            AutomationCommand(
                name: "downloadVoice",
                area: .readAloud,
                summary: "Starts downloading a neural voice's pack, as the card's Download does: the voice becomes the language's pending voice and a parked reading starts with the Apple voice. Replies {result}: started, needsAcknowledgement (the licence sheet opened), busy (another voice is downloading) or unavailable (managed Mac, installed, or no renderer).",
                kind: .mutating,
                args: [
                    .init(name: "voiceID", kind: .string(), required: true, summary: "A neural VoiceID, e.g. supertonic-3/F1"),
                    .init(name: "language", kind: .string(), required: false, summary: "Language the card is for; defaults to the open chooser's or the reading's"),
                ],
                followsWith: ["waitForVoiceDownload"],
                handler: { args, ctx in
                    let raw = try args.string("voiceID")
                    guard let voice = VoiceID(rawValue: raw), case .neural = voice.kind else {
                        throw AutomationError.invalidArgs(field: "voiceID", reason: "not a neural VoiceID: \(raw)")
                    }
                    let controller = ctx.model.readAloud
                    let language = try args.optionalString("language")
                        ?? controller.voicePrompt?.language ?? controller.item?.language ?? "en"
                    let result = ctx.model.downloadVoice(voice, for: language)
                    return .object(["result": .string(Self.startName(result))])
                }
            ),

            AutomationCommand(
                name: "cancelVoiceDownload",
                area: .readAloud,
                summary: "Cancels the voice download in flight, as the card's Cancel does. Replies {cancelled}.",
                kind: .mutating,
                handler: { _, ctx in
                    let running = ctx.model.voiceDownloads.isBusy
                    ctx.model.cancelVoiceDownload()
                    return .object(["cancelled": .bool(running)])
                }
            ),

            AutomationCommand(
                name: "answerVoiceAcknowledgement",
                area: .test,
                summary: "Test mode: answers the Supertonic license sheet: accept starts the download and remembers the answer, otherwise nothing downloads. Replies {answered}.",
                kind: .mutating,
                args: [
                    .init(name: "accept", kind: .boolean, required: true, summary: "Agree and download, or cancel"),
                ],
                handler: { args, ctx in
                    let open = ctx.model.voiceDownloads.acknowledgement != nil
                    ctx.model.answerVoiceAcknowledgement(accept: try args.bool("accept"))
                    return .object(["answered": .bool(open)])
                }
            ),

            AutomationCommand(
                name: "deleteVoice",
                area: .readAloud,
                summary: "Deletes a downloaded voice pack, as Delete in Settings does; a reading with that pack stops first. Replies {deleted}.",
                kind: .mutating,
                args: [
                    .init(name: "pack", kind: .string(), required: true, summary: "A pack id, e.g. supertonic-3"),
                ],
                handler: { args, ctx in
                    let id = try args.string("pack")
                    guard VoiceCatalog.pack(id: id) != nil else {
                        throw AutomationError.invalidArgs(field: "pack", reason: "not a voice pack: \(id)")
                    }
                    await ctx.model.deleteVoicePack(id)
                    return .object(["deleted": .bool(!ctx.model.readAloud.appleInventory.installedPacks.contains(id))])
                }
            ),

            AutomationCommand(
                name: "waitForVoiceDownload",
                area: .readAloud,
                summary: "Resolves once no voice download is running. Replies {matched, observed, readAloud}.",
                kind: .waiter,
                args: [
                    .init(name: "timeoutMs", kind: .integer, required: false, summary: "Timeout in ms", defaultValue: .int(10_000)),
                ],
                handler: { args, ctx in
                    let timeoutMs = (try args.optionalInt("timeoutMs")) ?? 10_000
                    return await waitForCondition(
                        ctx: ctx,
                        timeoutMs: timeoutMs,
                        observed: { ["voiceDownload": ParolaAutomationServer.voiceDownloadState(ctx.model)] },
                        predicate: { !ctx.model.voiceDownloads.isBusy },
                        successFields: { ["readAloud": ParolaAutomationServer.readAloudState(ctx.model)] }
                    )
                }
            ),

            AutomationCommand(
                name: "configureMockVoiceDownload",
                area: .test,
                summary: "Test mode: sets how the mock voice store downloads: durationMs for the whole download, and mode succeed, failAt (fails once the progress reaches failAt, 0 to 1) or notEnoughSpace (refuses before any progress); speedFactor is what the speed check of a pack with a speed limit measures. Clear it with clearMocks scope speech.",
                kind: .mutating,
                args: [
                    .init(name: "durationMs", kind: .integer, required: false, summary: "Length of the download", defaultValue: .int(2_000)),
                    .init(name: "mode", kind: .string(enum: ["succeed", "failAt", "notEnoughSpace"]), required: false, summary: "How it ends", defaultValue: .string("succeed")),
                    .init(name: "failAt", kind: .double, required: false, summary: "With failAt: the progress that fails, 0 to 1", defaultValue: .double(0.5)),
                    .init(name: "speedFactor", kind: .double, required: false, summary: "The render time over audio time the speed check of a pack with a limit (Pocket French) measures", defaultValue: .double(0.4)),
                ],
                handler: { args, ctx in
                    guard let voice = ctx.model.readAloud.mockVoice else {
                        throw AutomationError.precondition("this launch reads with the real voice")
                    }
                    let mode: MockVoiceSettings.DownloadMode
                    switch (try args.optionalString("mode")) ?? "succeed" {
                    case "failAt": mode = .failAt(min(max((try args.optionalDouble("failAt")) ?? 0.5, 0), 1))
                    case "notEnoughSpace": mode = .notEnoughSpace
                    default: mode = .succeed
                    }
                    voice.configureDownload(
                        durationMs: (try args.optionalInt("durationMs")) ?? 2_000, mode: mode,
                        speedFactor: max((try args.optionalDouble("speedFactor")) ?? 0.4, 0)
                    )
                    return .object(["durationMs": .int(voice.downloadMs), "mode": .string((try args.optionalString("mode")) ?? "succeed")])
                }
            ),

            AutomationCommand(
                name: "openAppWindow",
                area: .test,
                summary: "Test mode: opens the About, the Acknowledgements or the Mini Player window (as View ▸ Show Mini Player does). Replies {opened}.",
                kind: .mutating,
                args: [
                    .init(name: "window", kind: .string(enum: Array(Self.appWindowScenes.keys).sorted()), required: true, summary: "Which window"),
                ],
                handler: { args, ctx in
                    guard let id = Self.appWindowScenes[try args.string("window")] else {
                        throw AutomationError.invalidArgs(field: "window", reason: "unknown window")
                    }
                    guard let open = ctx.model.openSceneWindowAction else {
                        throw AutomationError.precondition("no window scene has handed over its opener yet")
                    }
                    open(id)
                    return .object(["opened": .bool(true)])
                }
            ),

            AutomationCommand(
                name: "closeAppWindow",
                area: .test,
                summary: "Test mode: closes the About, the Acknowledgements or the Mini Player window, as its close button does. Replies {closed}, the number of windows closed.",
                kind: .mutating,
                args: [
                    .init(name: "window", kind: .string(enum: Array(Self.appWindowScenes.keys).sorted()), required: true, summary: "Which window"),
                ],
                handler: { args, ctx in
                    guard let id = Self.appWindowScenes[try args.string("window")] else {
                        throw AutomationError.invalidArgs(field: "window", reason: "unknown window")
                    }
                    let windows = NSApp.windows.filter { $0.identifier?.rawValue == id && $0.isVisible }
                    windows.forEach { $0.close() }
                    return .object(["closed": .int(windows.count)])
                }
            ),

            AutomationCommand(
                name: "installMockVoice",
                area: .test,
                summary: "Test mode: reads with a silent voice whose every sentence lasts msPerUnit. failAtUnit makes that sentence fail. Clear it with clearMocks scope speech.",
                kind: .mutating,
                args: [
                    .init(name: "msPerUnit", kind: .integer, required: false, summary: "How long each sentence plays, in ms", defaultValue: .int(MockVoiceSettings.defaultMsPerUnit)),
                    .init(name: "failAtUnit", kind: .integer, required: false, summary: "Sentence index that fails before any audio"),
                    .init(name: "languages", kind: .stringArray, required: false, summary: "Base languages the mock voices read; any other language has no voice"),
                    .init(name: "unusable", kind: .stringArray, required: false, summary: "Mock voice identifiers marked unusable for reading aloud"),
                ],
                handler: { args, ctx in
                    guard let voice = ctx.model.readAloud.mockVoice else {
                        throw AutomationError.precondition("this launch reads with the real voice")
                    }
                    let ms = (try args.optionalInt("msPerUnit")) ?? MockVoiceSettings.defaultMsPerUnit
                    guard ms > 0 else { throw AutomationError.invalidArgs(field: "msPerUnit", reason: "must be positive") }
                    let failAt = try args.optionalInt("failAtUnit")
                    voice.install(msPerUnit: ms, failAtUnit: failAt)
                    if let languages = try args.optionalStringArray("languages") {
                        voice.languages = Set(languages.map(ReadAloudVoices.key(for:)))
                    }
                    voice.unusableVoices = Set(try args.optionalStringArray("unusable") ?? [])
                    ctx.model.readAloud.refreshVoices()
                    return .object([
                        "installed": .bool(true),
                        "msPerUnit": .int(ms),
                        "failAtUnit": failAt.map { .int($0) } ?? .null,
                        "languages": .array(voice.languages.sorted().map { .string($0) }),
                        "unusable": .array(voice.unusableVoices.sorted().map { .string($0) }),
                    ])
                }
            ),

            AutomationCommand(
                name: "installMockVoicePack",
                area: .test,
                summary: "Test mode: marks a neural voice pack as installed and reads its voices with the silent mock voice, so a reading routes to that engine without a download. Clear it with clearMocks scope speech.",
                kind: .mutating,
                args: [
                    .init(name: "pack", kind: .string(), required: true, summary: "A neural pack id, e.g. supertonic-3 or pocket-tts-italian"),
                ],
                handler: { args, ctx in
                    guard let voice = ctx.model.readAloud.mockVoice else {
                        throw AutomationError.precondition("this launch reads with the real voice")
                    }
                    let id = try args.string("pack")
                    guard let pack = VoiceCatalog.pack(id: id), !pack.parts.isEmpty else {
                        throw AutomationError.invalidArgs(field: "pack", reason: "not a neural voice pack: \(id)")
                    }
                    voice.installPack(pack.id)
                    ctx.model.readAloud.refreshVoices()
                    return .object(["installed": .bool(true), "pack": .string(pack.id), "installedPacks": .array(voice.installedPacks.sorted().map { .string($0) })])
                }
            ),

            AutomationCommand(
                name: "nowPlaying",
                area: .test,
                summary: "Test mode: what Now Playing shows (the reading's or a transcript player's, whichever holds the keys), and a play/pause key, AirPods or Control Center command sent to it. Replies {published, source, title, isPlaying, unitIndex, unitCount, elapsed, duration, withdrawCount, handled}; source is reading or transcript, unitIndex and unitCount come with a reading, elapsed and duration with a transcript; handled is the command's answer: success, commandFailed or noItem (nothing published, so the key goes to another app).",
                kind: .mutating,
                args: [
                    .init(name: "command", kind: .string(enum: ["play", "pause", "toggle", "next", "previous"]), required: false, summary: "A command to send"),
                ],
                handler: { args, ctx in
                    var fields: [String: AutomationValue] = ["published": .bool(false), "withdrawCount": .int(0)]
                    guard let fake = ctx.model.nowPlayingOwner.system as? RecordingNowPlaying else { return .object(fields) }
                    if let raw = try args.optionalString("command") {
                        let command: NowPlayingCommand
                        switch raw {
                        case "play": command = .play
                        case "pause": command = .pause
                        case "next": command = .next
                        case "previous": command = .previous
                        default: command = .toggle
                        }
                        fields["handled"] = .string(Self.nowPlayingAnswer(fake.fire(command)))
                    }
                    fields["published"] = .bool(fake.isPublished)
                    fields["withdrawCount"] = .int(fake.withdrawCount)
                    if fake.isPublished, fake.lastWasClock, let last = fake.clocks.last {
                        fields["source"] = .string("transcript")
                        fields["title"] = .string(last.title)
                        fields["elapsed"] = .double(last.clock.elapsed)
                        fields["duration"] = .double(last.clock.duration)
                        fields["isPlaying"] = .bool(last.isPlaying)
                    } else if fake.isPublished, let last = fake.publications.last {
                        fields["source"] = .string("reading")
                        fields["title"] = .string(last.title)
                        fields["unitIndex"] = .int(last.unitIndex)
                        fields["unitCount"] = .int(last.unitCount)
                        fields["isPlaying"] = .bool(last.isPlaying)
                    }
                    return .object(fields)
                }
            ),
        ]
    }

    static func nowPlayingAnswer(_ status: MPRemoteCommandHandlerStatus) -> String {
        switch status {
        case .success: "success"
        case .commandFailed: "commandFailed"
        case .noActionableNowPlayingItem: "noItem"
        default: "other"
        }
    }

    static func startName(_ start: VoiceDownloadStart) -> String {
        switch start {
        case .started: "started"
        case .needsAcknowledgement: "needsAcknowledgement"
        case .busy: "busy"
        case .unavailable: "unavailable"
        }
    }

    static func voiceDownloadState(_ model: AppModel) -> AutomationValue {
        let board = model.voiceDownloads
        var failures: [String: AutomationValue] = [:]
        for (pack, failure) in board.failures {
            switch failure {
            case .cancelled: failures[pack] = .string("cancelled")
            case .failed: failures[pack] = .string("failed")
            case .notEnoughSpace: failures[pack] = .string("notEnoughSpace")
            }
        }
        return .object([
            "pack": board.job.map { .string($0.pack) } ?? .null,
            "voiceID": board.job.map { .string($0.voice.rawValue) } ?? .null,
            "progress": .double(board.job.map { model.modelDownload.lane.download($0.pack)?.fraction ?? 1 } ?? 0),
            "failures": .object(failures),
            "acknowledgement": .bool(board.acknowledgement != nil),
            "acknowledged": .bool(model.supertonicAcknowledged),
            "downloadsAllowed": .bool(model.voiceDownloadsAllowed),
            "installed": .array(board.installed.map { .string($0.id) }),
        ])
    }

    static func voiceOffers(for language: String, model: AppModel) -> AutomationValue {
        let installed = model.readAloud.appleInventory.installedPacks
        let packs = ReadAloudVoices.neuralPacks(for: language, installed: installed, downloadsAllowed: model.voiceDownloadsAllowed)
        let key = ReadAloudVoices.key(for: language)
        return .array(packs.flatMap { pack in
            (pack.voicesByLanguage[key] ?? []).map { option in
                AutomationValue.object([
                    "voiceID": .string(option.id.rawValue),
                    "name": .string(option.displayName),
                    "pack": .string(pack.id),
                    "engine": .string(pack.engine.rawValue),
                    "installed": .bool(installed.contains(pack.id)),
                    "recommended": .bool(ReadAloudVoices.isRecommended(pack, for: language)),
                    "default": .bool(option.isDefault),
                ])
            }
        })
    }

    static func refusalReply(_ refusal: ReadAloudRefusal?, key: String = "started") -> AutomationValue {
        guard let refusal else { return .object([key: .bool(true)]) }
        switch refusal {
        case .blocked(let reason):
            return .object([key: .bool(false), "reason": .string("blocked"), "blockedReason": .string(reason.rawValue)])
        case .noTranscript:
            return .object([key: .bool(false), "reason": .string("noTranscript")])
        case .unknownEntry:
            return .object([key: .bool(false), "reason": .string("unknownEntry")])
        case .nothingToRead:
            return .object([key: .bool(false), "reason": .string("nothingToRead")])
        case .needsVoice:
            return .object([key: .bool(false), "reason": .string("needsVoice")])
        case .noVoice:
            return .object([key: .bool(false), "reason": .string("noVoice")])
        case .introduction:
            return .object([key: .bool(false), "reason": .string("introduction")])
        case .nothingToResume:
            return .object([key: .bool(false), "reason": .string("nothingToResume")])
        }
    }

    static func voiceList(for language: String, model: AppModel) -> AutomationValue {
        let inventory = model.readAloud.appleInventory
        let ranked = ReadAloudVoices.candidates(for: language, in: inventory)
        let unusable = ReadAloudVoices.unusableVoices(for: language, in: inventory)
        func entry(_ voice: VoiceDescriptor, usable: Bool) -> AutomationValue {
            let quality: String
            switch voice.quality {
            case .premium: quality = "premium"
            case .enhanced: quality = "enhanced"
            case .default: quality = "default"
            }
            return .object([
                "voiceID": .string(VoiceID.apple(identifier: voice.identifier)?.rawValue ?? ""),
                "name": .string(voice.name),
                "quality": .string(quality),
                "personal": .bool(voice.isPersonal),
                "usable": .bool(usable),
            ])
        }
        var voices: [AutomationValue] = []
        if ReadAloudVoices.hasAppleVoice(for: language, in: inventory) {
            voices.append(.object([
                "voiceID": .string(VoiceID.appleAutomatic.rawValue), "name": .string("Automatic"),
                "quality": .null, "personal": .bool(false), "usable": .bool(true),
            ]))
        }
        voices += ranked.map { entry($0, usable: true) } + unusable.map { entry($0, usable: false) }
        return .object([
            "language": .string(ReadAloudVoices.key(for: language)),
            "voices": .array(voices),
            "saved": model.settings.readAloudVoices[ReadAloudVoices.key(for: language)].map { .string($0.rawValue) } ?? .null,
            "neural": Self.voiceOffers(for: language, model: model),
        ])
    }

    static func readingFields(_ model: AppModel) -> [String: AutomationValue] {
        let controller = model.readAloud
        return [
            "state": .string(controller.state.name),
            "pausedBy": controller.state.pauseReason.map { .string($0.rawValue) } ?? .null,
            "unitIndex": controller.item.map { .int($0.unitIndex) } ?? .null,
        ]
    }

    static func readAloudState(_ model: AppModel) -> AutomationValue {
        let controller = model.readAloud
        let item = controller.item
        var source: AutomationValue = .null
        if let item {
            switch item.source {
            case .transcript: source = .string("transcript")
            case .summary: source = .string("summary")
            case .translation: source = .string("translation")
            }
        }
        return .object([
            "state": .string(controller.state.name),
            "pausedBy": controller.state.pauseReason.map { .string($0.rawValue) } ?? .null,
            "source": source,
            "entryID": item.map { .string($0.entryID) } ?? .null,
            "unitIndex": item.map { .int($0.unitIndex) } ?? .null,
            "unitCount": item.map { .int($0.unitCount) } ?? .null,
            "language": item.map { .string($0.language) } ?? .null,
            "voiceID": item.map { .string($0.voice.rawValue) } ?? .null,
            "engine": item.map { .string(controller.activeEngine?.rawValue ?? Self.engineName(for: $0.voice)) } ?? .null,
            "speed": .double(controller.speed),
            "voicePrompt": controller.voicePrompt.map { prompt in
                var origin = "main"
                if case .entryWindow = prompt.origin { origin = "entryWindow" }
                return .object([
                    "language": .string(prompt.language), "state": .string(prompt.mode.rawValue), "origin": .string(origin),
                ])
            } ?? .null,
            "pendingVoices": .object(controller.pendingVoices.mapValues { .string($0.rawValue) }),
            "voiceDownload": Self.voiceDownloadState(model),
            "offers": .object(Self.offerLanguages(model).reduce(into: [:]) { $0[$1] = Self.voiceOffers(for: $1, model: model) }),
            "controlVisible": .bool(model.nowReadingLayout != .hidden),
            "activityHeld": .bool(controller.activityHeld),
            "blockedReason": model.readingBlockedReason.map { .string($0.rawValue) } ?? .null,
            "isFollowing": .bool(controller.isFollowing),
            "highlight": controller.currentHighlight.map(Self.highlightValue) ?? .null,
        ])
    }

    private static func offerLanguages(_ model: AppModel) -> [String] {
        let controller = model.readAloud
        let codes = [controller.voicePrompt?.language, controller.item?.language].compactMap { $0 }
            + Array(model.settings.readAloudVoices.keys) + Array(controller.pendingVoices.keys)
        return Array(Set(codes.map(ReadAloudVoices.key(for:)))).sorted()
    }

    private static func highlightValue(_ highlight: ReadingHighlight) -> AutomationValue {
        .object([
            "entryID": .string(highlight.entryID),
            "spans": .array(highlight.spans.map { span in
                .object([
                    "segmentID": .int(span.segmentID),
                    "location": .int(span.range.location),
                    "length": .int(span.range.length),
                    "inTranslation": .bool(span.inTranslation),
                ])
            }),
        ])
    }

    private static func engineName(for voice: VoiceID) -> String {
        switch voice.kind {
        case .appleAutomatic, .apple: SpeechEngineKind.apple.rawValue
        case .neural(let pack, _): VoiceCatalog.pack(id: pack)?.engine.rawValue ?? pack
        }
    }
}
