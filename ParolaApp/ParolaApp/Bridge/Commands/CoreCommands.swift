import Foundation
import ParolaCore

extension ParolaAutomationServer {
    func coreCommands() -> [AutomationCommand] {
        [
            AutomationCommand(
                name: "ping",
                area: .core,
                summary: "Liveness check; returns {pong: true}.",
                kind: .sync,
                handler: { _, _ in
                    .object(["pong": .bool(true)])
                }
            ),

            AutomationCommand(
                name: "_handshake",
                area: .core,
                summary: "Returns serverVersion, app version, and the commands this instance serves, for discovery.",
                kind: .sync,
                handler: { _, ctx in
                    let names = ctx.server.servedCommandNames()
                    let summaries = names.compactMap { name in ctx.server.command(named: name).map { (name, AutomationValue.string($0.summary)) } }
                    return .object([
                        "serverVersion": .int(ParolaAutomationServer.serverVersion),
                        "appVersion": .string(Parola.version),
                        "commands": .array(names.map { .string($0) }),
                        "summaries": .object(Dictionary(uniqueKeysWithValues: summaries)),
                        "capabilities": .array(ctx.server.capabilities().map { .string($0) }),
                    ])
                }
            ),

            AutomationCommand(
                name: "getState",
                area: .core,
                summary: "Hand-curated snapshot of AppModel state. While transcribing, phaseDetail carries progress, stage and hasPartialText.",
                kind: .sync,
                handler: { _, ctx in
                    ctx.server.snapshotState(residentModels: await ctx.model.modelResidency.residentModelNames())
                }
            ),

            AutomationCommand(
                name: "getSettings",
                area: .core,
                summary: "Returns the bridge-readable subset of the app's UserDefaults suite.",
                kind: .sync,
                handler: { _, ctx in
                    let d = ctx.model.defaults
                    var out: [String: AutomationValue] = [:]
                    for key in ParolaAutomationServer.writableSettingKeys.sorted() {
                        out[key] = AutomationValue(d.object(forKey: key))
                    }
                    out["watchedFolders"] = ParolaAutomationServer.watchedFoldersValue(ctx.model)
                    return .object(out)
                }
            ),

            AutomationCommand(
                name: "getStateRevision",
                area: .core,
                summary: "Returns a counter that rises after each bridge command that changes app state. Changes made in Parola's window don't move it.",
                kind: .sync,
                handler: { _, ctx in
                    .object(["revision": .int(ctx.server.currentRevision())])
                }
            ),

            AutomationCommand(
                name: "dismissError",
                area: .core,
                summary: "Clears the current failed phase.",
                kind: .mutating,
                handler: { _, ctx in
                    ctx.model.dismissError()
                    return .object(["dismissed": .bool(true)])
                }
            ),

            AutomationCommand(
                name: "cancel",
                area: .core,
                summary: "Cancels the current cancellable operation, never a take that records or is paused (stopRecording ends that). Returns {cancelled: true} once the run has unwound, {cancelling: true} while it is still stopping, {cancelled: false} when there was nothing to cancel.",
                kind: .mutating,
                handler: { _, ctx in
                    guard ctx.model.cancelCurrentWork() else { return .object(["cancelled": .bool(false)]) }
                    guard await ctx.model.awaitCancelSettled(within: .seconds(2)) else {
                        return .object(["cancelling": .bool(true)])
                    }
                    return .object(["cancelled": .bool(true)])
                }
            ),

            AutomationCommand(
                name: "pressNoticeAction",
                area: .test,
                summary: "Test mode: presses a button under the page by the id getState lists in exportNotice.actions, takeSavedNotice.actions or arrivalNotice.actions, the way a click does. Replies {pressed, notice, takeSavedNotice, arrivalNotice}, plus copied after a saved take's Copy; pressed is false when nothing drawn has that button: while the Stage holds a take and draws none, or for the saved take's toast away from its take.",
                kind: .mutating,
                args: [
                    .init(name: "actionID", kind: .string(), required: true, summary: "The button's id, from getState's exportNotice, takeSavedNotice or arrivalNotice actions"),
                ],
                handler: { args, ctx in
                    let id = try args.string("actionID")
                    var pressed = false
                    var copied: String?
                    if !ctx.model.noticesWaitForStage {
                        if let action = ctx.model.exportNotice?.actions.first(where: { $0.id.uuidString == id }) {
                            ctx.model.performNoticeAction(action)
                            pressed = true
                        } else {
                            (pressed, copied) = await ParolaAutomationServer.pressToastButton(id, model: ctx.model)
                        }
                    }
                    var reply: [String: AutomationValue] = [
                        "pressed": .bool(pressed),
                        "notice": ParolaAutomationServer.exportNoticeState(ctx.model.exportNotice),
                        "takeSavedNotice": ParolaAutomationServer.takeSavedState(ctx.model),
                        "arrivalNotice": ParolaAutomationServer.arrivalNoticeState(ctx.model),
                    ]
                    if let copied { reply["copied"] = .string(copied) }
                    return .object(reply)
                }
            ),

            AutomationCommand(
                name: "getTranscript",
                area: .core,
                summary: "Returns the open transcript's text and metadata, or null. text is the trimmed segments joined by spaces, as parola_transcribe returns it; speakerText, present when a segment has a speaker, is the speaker-labelled lines the LLM features send. chapters (id, title, start) and flags (id, time, label) are in time order, as the transcript shows them.",
                kind: .sync,
                handler: { _, ctx in
                    guard let t = ctx.model.transcript else { return .null }
                    var reply: [String: AutomationValue] = [
                        "text": .string(t.text),
                        "language": .string(t.language),
                        "modelName": .string(t.modelName),
                        "segmentCount": .int(t.segments.count),
                        "durationSeconds": .double(t.durationSeconds ?? 0),
                        "chapters": .array(ctx.model.smartChapters.map { chapter in
                            .object(["id": .string(chapter.id), "title": .string(chapter.title), "start": .double(chapter.start)])
                        }),
                        "flags": .array(ctx.model.selectedEntryFlags.map { flag in
                            .object([
                                "id": .string(flag.id.uuidString),
                                "time": .double(flag.time),
                                "label": flag.label.map { .string($0) } ?? .null,
                            ])
                        }),
                    ]
                    if t.segments.contains(where: { $0.speaker?.isEmpty == false }) {
                        reply["speakerText"] = .string(t.promptText)
                    }
                    return .object(reply)
                }
            ),
        ]
    }
}
