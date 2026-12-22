import Foundation
import ParolaCore

extension ParolaAutomationServer {
    func recordingCommands() -> [AutomationCommand] {
        [
            AutomationCommand(
                name: "startRecording",
                area: .recording,
                summary: "Starts recording from microphone or system audio. Stop transcribes the take, whatever the When a recording stops setting says.",
                kind: .mutating,
                args: [
                    .init(
                        name: "source",
                        kind: .string(enum: ["microphone", "systemAudio"]),
                        required: false,
                        summary: "Audio source",
                        defaultValue: .string("microphone")
                    ),
                    .init(
                        name: "category",
                        kind: .string(enum: EntryCategory.allCases.map(\.rawValue)),
                        required: false,
                        summary: "EntryCategory rawValue for the resulting library entry; without one, systemAudio files as meeting, microphone as transcription"
                    ),
                    .init(
                        name: "targetBundleIDs",
                        kind: .stringArray,
                        required: false,
                        summary: "Capture only these apps' audio (systemAudio source only)"
                    ),
                ],
                asksFirst: { _, _ in .audio },
                handler: { args, ctx in
                    let source = (try args.optionalString("source")) ?? "microphone"
                    let recordSource: AppModel.RecordSource = (source == "systemAudio") ? .systemAudio : .microphone
                    try ctx.require(recordSource.feature)
                    let category = try args.optionalString("category").flatMap(EntryCategory.init(rawValue:))
                    let targets = try args.optionalStringArray("targetBundleIDs") ?? []
                    do {
                        try await ctx.model.waitToStartTake(recordSource)
                    } catch let error as IntentActionError {
                        throw AutomationError.precondition(error.localizedDescription)
                    }
                    ctx.model.pendingRecordingCategory = category
                    if !targets.isEmpty { ctx.model.pendingCaptureBundleIDs = Set(targets) }
                    ctx.model.startRecording(source: recordSource, wantsTranscript: true)
                    return .object([
                        "started": .bool(true),
                        "source": .string(source),
                        "category": .string((category ?? AppModel.defaultCategory(for: recordSource)).rawValue),
                    ])
                }
            ),

            AutomationCommand(
                name: "stopRecording",
                area: .recording,
                summary: "Stops recording and starts transcription; a take still counting in or starting ends the way Cancel ends it.",
                kind: .mutating,
                handler: { _, ctx in
                    ctx.model.stopTake()
                    return .object(["stopped": .bool(true)])
                }
            ),

            AutomationCommand(
                name: "pauseRecording",
                area: .test,
                summary: "Pauses the take that is recording, as the Stage's Pause does. Test-mode only.",
                kind: .mutating,
                handler: { _, ctx in
                    let paused = ctx.model.pauseTake()
                    return .object([
                        "paused": .bool(paused),
                        "recording": ParolaAutomationServer.recordingState(of: ctx.model, now: Date()),
                    ])
                }
            ),

            AutomationCommand(
                name: "resumeRecording",
                area: .test,
                summary: "Resumes a paused take. Test-mode only.",
                kind: .mutating,
                handler: { _, ctx in
                    let resumed = ctx.model.resumeTake()
                    return .object([
                        "resumed": .bool(resumed),
                        "recording": ParolaAutomationServer.recordingState(of: ctx.model, now: Date()),
                    ])
                }
            ),

            AutomationCommand(
                name: "addRecordingMarker",
                area: .test,
                summary: "Marks this moment of the take, as ⌘B on the Stage does, or as a pick from its marker menu with label. Test-mode only.",
                kind: .mutating,
                args: [
                    .init(name: "label", kind: .string(), required: false, summary: "The marker's label, as one picked from the marker menu"),
                ],
                handler: { args, ctx in
                    let marker = ctx.model.addTakeMarker(label: try args.optionalString("label"))
                    return .object([
                        "marker": marker.map { .double($0) } ?? .null,
                        "recording": ParolaAutomationServer.recordingState(of: ctx.model, now: Date()),
                    ])
                }
            ),

            AutomationCommand(
                name: "setRecordingMicMuted",
                area: .test,
                summary: "Mutes or unmutes the take's microphone, as Mute Microphone does on the Stage, the pill and the menu bar item. Replies {changed, recording}; changed is false for a take with no microphone or nothing to change. Test-mode only.",
                kind: .mutating,
                args: [
                    .init(name: "on", kind: .boolean, required: true, summary: "True mutes, false unmutes"),
                ],
                handler: { args, ctx in
                    let changed = ctx.model.setTakeMicMuted(try args.bool("on"))
                    return .object([
                        "changed": .bool(changed),
                        "recording": ParolaAutomationServer.recordingState(of: ctx.model, now: Date()),
                    ])
                }
            ),

            AutomationCommand(
                name: "switchRecordingMicrophone",
                area: .test,
                summary: "Moves the take's microphone to an input, as a pick in the Stage's device menu or the menu bar item's Microphone menu does: before capture it changes the saved microphone, during capture it switches this take only. Replies {accepted, recording}; recording.warning carries the switch's line. Test-mode only.",
                kind: .mutating,
                args: [
                    .init(name: "uid", kind: .string(), required: false, summary: "Input device UID; empty or absent for System Default"),
                    .init(name: "name", kind: .string(), required: false, summary: "The input's name as the menu shows it"),
                ],
                handler: { args, ctx in
                    let accepted = ctx.model.chooseTakeInput(try args.optionalString("uid") ?? "", name: try args.optionalString("name"))
                    return .object([
                        "accepted": .bool(accepted),
                        "recording": ParolaAutomationServer.recordingState(of: ctx.model, now: Date()),
                    ])
                }
            ),

            AutomationCommand(
                name: "discardRecording",
                area: .test,
                summary: "The Stage's confirmed Discard: the take's audio is deleted and nothing is saved. Test-mode only.",
                kind: .mutating,
                handler: { _, ctx in
                    let takeID = ctx.model.recording?.takeID
                    await ctx.model.discardTake()
                    return .object([
                        "discarded": .bool(takeID != nil && ctx.model.recording?.takeID != takeID),
                        "recording": ParolaAutomationServer.recordingState(of: ctx.model, now: Date()),
                    ])
                }
            ),

            AutomationCommand(
                name: "answerRecoveryOffer",
                area: .test,
                summary: "Answers the offer a launch makes for a take or run the last quit left behind, as its buttons do: open restores it on screen, save keeps it in the library unopened, discard deletes it (its confirmation answered yes). Replies {answered, kind}; answered is false when no offer is up. Test-mode only.",
                kind: .mutating,
                args: [
                    .init(name: "choice", kind: .string(enum: ["open", "save", "discard"]), required: true, summary: "The button to press"),
                ],
                handler: { args, ctx in
                    let choice = try args.string("choice")
                    guard let offer = ctx.model.pendingRecovery else {
                        return .object(["answered": .bool(false), "kind": .null])
                    }
                    switch choice {
                    case "open": ctx.model.acceptPendingRecovery()
                    case "save": ctx.model.declinePendingRecovery()
                    default: ctx.model.discardPendingRecovery()
                    }
                    return .object([
                        "answered": .bool(ctx.model.pendingRecovery?.id != offer.id),
                        "kind": .string(offer.kind.rawValue),
                    ])
                }
            ),

            AutomationCommand(
                name: "toggleLiveCaptions",
                area: .recording,
                summary: "Toggles live captions; waits up to 1s for the flip.",
                kind: .mutating,
                asksFirst: { _, model in model.liveCaptions?.isActive == true ? nil : .audio },
                handler: { _, ctx in
                    try ctx.require(.liveCaptions)
                    let before = ctx.model.liveCaptions?.isActive ?? false
                    ctx.model.toggleLiveCaptions()
                    _ = await pollUntilHolds(on: ctx.model.clock, timeoutMs: 1_000) {
                        (ctx.model.liveCaptions?.isActive ?? false) != before
                    }
                    return .object(["liveCaptionsActive": .bool(ctx.model.liveCaptions?.isActive ?? false)])
                }
            ),

            AutomationCommand(
                name: "getLiveCaptionsState",
                area: .recording,
                summary: "Returns the live-captions state (active, partial, confirmed lines as shown, translate target and note).",
                kind: .sync,
                asksFirst: { _, model in
                    guard let state = model.liveCaptions?.state,
                          !state.partial.isEmpty || !state.confirmedLines.isEmpty || !state.displayedText.isEmpty
                    else { return nil }
                    return .captions
                },
                handler: { _, ctx in
                    let s = ctx.model.liveCaptions?.state ?? LiveCaptionsState()
                    return .object([
                        "isActive": .bool(s.isActive),
                        "isLoading": .bool(s.isLoading),
                        "partial": .string(s.partial),
                        "confirmedLines": .array(s.confirmedLines.map { .string($0) }),
                        "displayedText": .string(s.displayedText),
                        "error": s.error.map { .string($0) } ?? .null,
                        "source": .string(ctx.model.liveCaptionsSource.setting),
                        "translateTarget": .string(ctx.model.liveCaptions?.translateTarget.setting ?? ""),
                        "translationNote": ctx.model.liveCaptions?.translationNote.map { .string($0) } ?? .null,
                    ])
                }
            ),

            AutomationCommand(
                name: "getLiveTranscript",
                area: .recording,
                summary: "The live transcript of the take recording now: its lines with their speakers, the unsettled tail, whether it is behind, and the full passes waiting or running.",
                kind: .sync,
                handler: { _, ctx in
                    let model = ctx.model
                    var lines: [AutomationValue] = []
                    for segment in model.liveSegments {
                        let speaker: AutomationValue = segment.speaker.map { AutomationValue.string($0) } ?? .null
                        lines.append(.object([
                            "id": .int(segment.id),
                            "speaker": speaker,
                            "text": .string(segment.text),
                            "start": .double(Double(segment.start)),
                            "end": .double(Double(segment.end)),
                        ]))
                    }
                    var passes: [AutomationValue] = []
                    for (id, state) in model.livePassStates {
                        let reading = Self.livePassReading(state)
                        let fraction: AutomationValue = reading.fraction.map { AutomationValue.double($0) } ?? .null
                        passes.append(.object([
                            "entryID": .string(id),
                            "state": .string(reading.name),
                            "fraction": fraction,
                        ]))
                    }
                    return .object([
                        "lines": .array(lines),
                        "partial": .string(model.livePartialText),
                        "behind": .bool(model.recording?.liveBehind ?? false),
                        "panelShown": .bool(model.liveTranscriptPanelShown),
                        "keepOnTop": .bool(model.settings.liveTranscriptKeepOnTop),
                        "pinned": .bool(model.liveTranscriptPinned),
                        "desktopInFront": model.liveTranscriptDesktopInFront().map { .bool($0) } ?? .null,
                        "passes": .array(passes),
                    ])
                }
            ),

            AutomationCommand(
                name: "setLiveTranscriptPanel",
                area: .recording,
                summary: "Shows or hides the floating Live Transcript panel of the take recording now; the panel only exists for a take with live text.",
                kind: .mutating,
                args: [.init(name: "on", kind: .boolean, required: true, summary: "True to show the panel, false to hide it")],
                handler: { args, ctx in
                    let on = try args.bool("on")
                    guard ctx.model.liveTranscriptTakeIsOn else {
                        throw AutomationError.precondition("no take with a live transcript is recording")
                    }
                    if on { ctx.model.showLiveTranscript() } else { ctx.model.closeLiveTranscript() }
                    return .object(["requested": .bool(on)])
                }
            ),

            AutomationCommand(
                name: "setLiveCaptionsSource",
                area: .recording,
                summary: "Chooses what live captions listen to; a running session restarts on it and keeps its lines.",
                kind: .mutating,
                args: [
                    .init(
                        name: "source",
                        kind: .string(),
                        required: true,
                        summary: "\"microphone\", \"systemAudio\", or \"app:<bundleID>\""
                    ),
                ],
                asksFirst: { _, model in model.liveCaptions?.isActive == true ? .audio : nil },
                handler: { args, ctx in
                    try ctx.require(.liveCaptions)
                    let setting = try args.string("source")
                    guard CaptionSource(setting: setting).setting == setting else {
                        throw AutomationError.invalidArgs(field: "source", reason: "expected microphone, systemAudio or app:<bundleID>")
                    }
                    await ctx.model.chooseLiveCaptionsSource(setting)
                    return .object(["source": .string(ctx.model.liveCaptionsSource.setting)])
                }
            ),

            AutomationCommand(
                name: "listCaptionApps",
                area: .recording,
                summary: "The running apps live captions can listen to: those with an audio process, meeting apps first.",
                kind: .sync,
                handler: { _, ctx in
                    ctx.model.captionApps.refresh()
                    return .object(["apps": .array(ctx.model.captionApps.apps.map { app in
                        .object([
                            "bundleID": .string(app.bundleID),
                            "name": .string(app.name),
                            "isMeetingApp": .bool(app.isMeetingApp),
                        ])
                    })])
                }
            ),

            AutomationCommand(
                name: "setUseStreaming",
                area: .recording,
                summary: "Enables or disables streaming decoding.",
                kind: .mutating,
                args: [
                    .init(name: "on", kind: .boolean, required: true, summary: "true to enable streaming"),
                ],
                handler: { args, ctx in
                    let on = try args.bool("on")
                    ctx.model.settings.useStreaming = on
                    return .object(["useStreaming": .bool(on)])
                }
            ),

            AutomationCommand(
                name: "setTranslate",
                area: .recording,
                summary: "Enables or disables translate-to-English mode.",
                kind: .mutating,
                args: [
                    .init(name: "on", kind: .boolean, required: true, summary: "true to enable translate"),
                ],
                handler: { args, ctx in
                    let on = try args.bool("on")
                    ctx.model.settings.translate = on
                    return .object(["translate": .bool(on)])
                }
            ),
        ]
    }
}
