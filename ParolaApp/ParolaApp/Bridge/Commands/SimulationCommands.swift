import AppKit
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
                            "question.start",
                            "translation.start",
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
                        if ctx.model.settings.dictationEnabled {
                            ctx.model.stopDictationFromIntent()
                        } else {
                            ctx.model.startDictationFromIntent()
                        }
                    case "question.start":
                        try ctx.require(.ai)
                        ctx.model.startDictationFromIntent(.question)
                    case "translation.start":
                        ctx.model.startDictationFromIntent(.translation)
                    case "mic.start":
                        if !micTakeRunning { ctx.model.toggleMicRecording() }
                    case "mic.toggle":
                        ctx.model.toggleMicRecording()
                    case "mic.stop":
                        if micTakeRunning, ctx.model.recording?.state != .finishing { ctx.model.toggleMicRecording() }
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
                name: "simulateMeetingCall",
                area: .test,
                summary: "Starts a call in the named app the way the meeting detector does, which raises the call banner; without an app, Not Now on the banner. Test-mode only.",
                kind: .mutating,
                args: [
                    .init(name: "app", kind: .string(), required: false, summary: "App name, e.g. Microsoft Teams"),
                ],
                handler: { args, ctx in
                    if let app = try args.optionalString("app") {
                        ctx.model.meetingCallStarted(app)
                    } else {
                        ctx.model.dismissMeetingPrompt()
                        ctx.model.detectedMeetingAppName = nil
                    }
                    return .object(["meetingDetectedApp": ctx.model.meetingDetectedApp.map { .string($0) } ?? .null])
                }
            ),

            AutomationCommand(
                name: "simulateCallYield",
                area: .test,
                summary: "Says a call started or ended, as the watcher does once another app has held the microphone past its settle. A WhisperKit file run decodes slower while one is on. Test-mode only. Replies {callActive, slowsRuns}.",
                kind: .mutating,
                args: [
                    .init(name: "on", kind: .boolean, required: true, summary: "true while the call lasts"),
                ],
                handler: { args, ctx in
                    ctx.model.callYield.setCallActive(try args.bool("on"))
                    let state = ctx.model.callYield.current
                    return .object(["callActive": .bool(state.callActive), "slowsRuns": .bool(state.slowsRuns)])
                }
            ),

            AutomationCommand(
                name: "simulateSystemSleep",
                area: .test,
                summary: "Runs what the Mac's sleep or wake does to the take, to Live Captions and to a reading, with the slept length given instead of waited for. It never puts the Mac to sleep. Replies {phase, recording}.",
                kind: .mutating,
                args: [
                    .init(name: "phase", kind: .string(enum: ["sleep", "wake"]), required: true, summary: "sleep pauses the take and stops the captions; wake brings them back"),
                    .init(name: "asleepSeconds", kind: .double, required: false, summary: "With wake: how long the Mac slept in seconds, 60 when left out; a sleep of 10 minutes or more leaves the take paused", defaultValue: .double(60)),
                ],
                handler: { args, ctx in
                    let phase = try args.string("phase")
                    if phase == "sleep" {
                        ctx.model.systemWillSleep(at: Date())
                        ctx.model.readAloud.postSystemEvent(NSWorkspace.willSleepNotification)
                    } else {
                        ctx.model.readAloud.postSystemEvent(NSWorkspace.didWakeNotification)
                        await ctx.model.systemDidWake(asleepFor: try args.optionalDouble("asleepSeconds") ?? 60)
                    }
                    return .object([
                        "phase": .string(phase),
                        "recording": ParolaAutomationServer.recordingState(of: ctx.model, now: Date()),
                    ])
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
                asksFirst: { args, model in (try? args.string("event")) == "start" && model.settings.meetingAutoRecord ? .audio : nil },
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
