import Foundation

extension ParolaAutomationServer {
    func simulationCommands() -> [AutomationCommand] {
        [
            AutomationCommand(
                name: "simulateHotkey",
                area: .test,
                summary: "Fires the same callback a global hotkey would. Test-mode only.",
                kind: .mutating,
                args: [
                    .init(
                        name: "name",
                        kind: .string(enum: [
                            "dictation.start",
                            "dictation.stop",
                            "dictation.toggle",
                            "mic.start",
                            "mic.stop",
                            "mic.toggle",
                            "captions.toggle",
                            "scratchpad.toggle",
                        ]),
                        required: true,
                        summary: "Hotkey identifier"
                    ),
                ],
                handler: { args, ctx in
                    let name = try args.string("name")
                    let micTakeRunning = ctx.model.takeIsRunning && ctx.model.recording?.source == .microphone
                    switch name {
                    case "dictation.start":
                        ctx.model.startDictationFromIntent()
                    case "dictation.stop":
                        ctx.model.stopDictationFromIntent()
                    case "dictation.toggle":
                        if ctx.model.dictationEnabled {
                            ctx.model.stopDictationFromIntent()
                        } else {
                            ctx.model.startDictationFromIntent()
                        }
                    case "mic.start":
                        if !micTakeRunning { ctx.model.toggleMicRecording() }
                    case "mic.toggle":
                        ctx.model.toggleMicRecording()
                    case "mic.stop":
                        if micTakeRunning { ctx.model.toggleMicRecording() }
                    case "captions.toggle":
                        SystemShortcut.liveCaptions.perform(on: ctx.model)
                    case "scratchpad.toggle":
                        SystemShortcut.scratchpad.perform(on: ctx.model)
                    default:
                        throw AutomationError.invalidArgs(field: "name", reason: "unknown hotkey: \(name)")
                    }
                    return .object(["fired": .string(name)])
                }
            ),

            AutomationCommand(
                name: "simulateCall",
                area: .test,
                summary: "Starts, ends or quits a call in a watched app past the settles, as if Core Audio had reported it. It never reads Core Audio or runs a script. Replies {bundleID, event, name}.",
                kind: .mutating,
                args: [
                    .init(name: "bundleID", kind: .string(), required: true, summary: "Bundle identifier of the app"),
                    .init(name: "event", kind: .string(enum: ["start", "end", "quit"]), required: true, summary: "start adds the app to the apps using the microphone and starts its call; end removes it and ends the call; quit ends it as a quit"),
                    .init(name: "host", kind: .string(), required: false, summary: "With start in a browser: the front tab's host, which names the call (meet.google.com is Google Meet)"),
                    .init(name: "playing", kind: .boolean, required: false, summary: "With end: the app still plays sound, so the end is not quiet"),
                ],
                asksFirst: { args, model in (try? args.string("event")) == "start" && model.meetingAutoRecord ? .audio : nil },
                handler: { args, ctx in
                    let bundleID = try args.string("bundleID")
                    let event = try args.string("event")
                    let detector = ctx.model.meetingDetector
                    let calledBefore = detector.name(forBundleID: bundleID)
                    switch event {
                    case "start":
                        detector.simulateStart(bundleID: bundleID, host: try args.optionalString("host"))
                    case "end":
                        detector.simulateEnd(bundleID: bundleID, playing: try args.optionalBool("playing") ?? false)
                    default:
                        detector.simulateQuit(bundleID: bundleID)
                    }
                    return .object([
                        "bundleID": .string(bundleID),
                        "event": .string(event),
                        "name": .string(event == "start" ? detector.name(forBundleID: bundleID) : calledBefore),
                    ])
                }
            ),
        ]
    }
}
