import Foundation
import AppKit
import ParolaCore
import ParolaDictation

extension ParolaAutomationServer {
    func lifecycleCommands() -> [AutomationCommand] {
        [
            AutomationCommand(
                name: "quit",
                area: .lifecycle,
                summary: "Stops and saves a take in progress, as the quit prompt's Stop and Save does, cancels the rest of the in-flight work, removes the bridge discovery file, and terminates the app.",
                kind: .async,
                handler: { _, ctx in
                    let model = ctx.model
                    await model.stopAndSaveTakeForQuit()
                    model.cancelAllTasks()
                    ctx.server.stop()
                    let library = model.library
                    let terminate = ctx.server.terminateApp
                    Task { @MainActor in
                        await library.flush()
                        try? await Task.sleep(for: .milliseconds(50))
                        // The app delegate turns a terminate down while a quit is pending, and this one has done its waiting.
                        model.quitPending = false
                        terminate()
                    }
                    return .object(["terminating": .bool(true)])
                }
            ),

            AutomationCommand(
                name: "answerAutomationConsent",
                area: .test,
                summary: "Test mode: answers the question that asks to allow automation to record or use files, to reach a new place online or to delete for good, or a link to record, the way a click on its buttons does, and closes it. Replies {answered}; false when no question is up.",
                kind: .mutating,
                args: [
                    .init(name: "allow", kind: .boolean, required: true, summary: "true for Allow Until Quit, false for Don't Allow"),
                ],
                handler: { args, ctx in
                    let consent = ctx.model.automationConsent
                    let answer: AutomationConsent.Answer = try args.bool("allow") ? .allow : .deny
                    let answered = consent.answerOpenQuestion(answer) || consent.outside.answerOpenQuestion(answer)
                        || consent.deletions.answerOpenQuestion(answer) || consent.links.answerOpenQuestion(answer)
                    return .object(["answered": .bool(answered)])
                }
            ),

            AutomationCommand(
                name: "waitForAutomationConsent",
                area: .lifecycle,
                summary: "Puts up the question a request to record or use a file would, or joins the one already up, and waits for the answer without touching any file. Replies {answer, asking}: answer is allowed, denied or timedOut, and the question stays up after a timeout.",
                kind: .waiter,
                args: [
                    .init(name: "timeoutMs", kind: .integer, required: false, summary: "How long to wait for the answer, in ms, at most 600000", defaultValue: .int(120_000)),
                ],
                handler: { args, ctx in
                    let timeoutMs = (try args.optionalInt("timeoutMs")) ?? 120_000
                    let longest = Int(AutomationConsent.longestWait.components.seconds) * 1000
                    guard (1...longest).contains(timeoutMs) else {
                        throw AutomationError.invalidArgs(field: "timeoutMs", reason: "must be between 1 and \(longest)")
                    }
                    let consent = ctx.model.automationConsent.awaited
                    let answer = await consent.waitForAnswer(within: .milliseconds(timeoutMs))
                    return .object(["answer": .string(answer.rawValue), "asking": .bool(consent.asking)])
                }
            ),

            AutomationCommand(
                name: "resetTestState",
                area: .test,
                summary: "Wipes in-memory and on-disk state, once a take still saving lands (5 s at most). Test-mode only.",
                kind: .mutating,
                handler: { _, ctx in
                    let model = ctx.model
                    model.coveredNotice = nil
                    model.cancelAllTasks()
                    model.modelDownload.lane.cancelAll()
                    await ctx.server.releaseHeldStreamingStart()
                    await model.settleTakeWork(within: .seconds(5))
                    model.dismissTakeSaved()
                    model.forgetTakeSession()
                    model.abortDictation()
                    await model.unloadTranscriptionSession()
                    model.batchJobs = []
                    model.clearLoadedEntry()
                    model.phase = .idle
                    model.libraryEntries = []
                    model.dictationHistory.clear()
                    await model.dictationHistory.settle()
                    model.dictationHistorySelection = []
                    model.dictationHistoryQuery = ""
                    let libraryURL = model.library.libraryURL
                    try? FileManager.default.removeItem(at: libraryURL)
                    model.folderFilter = nil
                    model.labels.labelFilter = nil
                    await model.reloadFolders()
                    await model.labels.reload()
                    await model.library.dropCaches()
                    for key in model.defaults.dictionaryRepresentation().keys {
                        model.defaults.removeObject(forKey: key)
                    }
                    model.reloadSettings()
                    model.refreshLibrary()
                    await MockTranscriberRegistry.shared.clear()
                    MockStreamingTranscriberRegistry.shared.clear()
                    await MockLanguageModelStore.shared.withLease { await MockLanguageModelStore.shared.clear() }
                    await MockAudioSourceRegistry.shared.clear()
                    CapturedInsertionStore.shared.clear()
                    model.linkFetcher = model.linkTools.makeFetcher()
                    return .object(["reset": .bool(true)])
                }
            ),
        ]
    }
}
