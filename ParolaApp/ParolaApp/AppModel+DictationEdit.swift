import AppKit
import Foundation
import os
import ParolaCore
import ParolaDictation

/// What running an edit came to: the text that replaces the selection, or why nothing changed.
enum DictationEditOutcome: Equatable, Sendable {
    case edited(String, doubts: [String] = [])
    case refused(String)
}

enum DictationEditText {
    /// What to look at in a rewrite that went in; nil when nothing is in doubt.
    static func check(_ doubts: [String], bundle: Bundle = .main) -> String? {
        doubts.isEmpty ? nil : String(localized: "Edited. Check: \(Self.list(doubts))", bundle: bundle)
    }

    /// The first few, so a line stays a line.
    static func list(_ words: [String]) -> String {
        words.prefix(3).joined(separator: ", ") + (words.count > 3 ? "…" : "")
    }

    static func tooLong(onMac: Bool, bundle: Bundle = .main) -> String {
        onMac
            ? String(localized: "Selection too long to edit on this Mac", bundle: bundle)
            : String(localized: "Selection too long to edit", bundle: bundle)
    }

    static func secure(bundle: Bundle = .main) -> String {
        String(localized: "Parola doesn't read or edit password fields.", bundle: bundle)
    }

    static func nothingSelected(bundle: Bundle = .main) -> String {
        String(localized: "Select some text first.", bundle: bundle)
    }

    static func busy(bundle: Bundle = .main) -> String {
        String(localized: "Wait for the dictation in progress to finish, then edit again.", bundle: bundle)
    }

    static func failed(_ failure: DictationCleanupFailure, bundle: Bundle = .main) -> String {
        switch failure {
        case .modelUnavailable, .fallbackUnavailable:
            String(localized: "Not edited: the on-device model isn't available right now", bundle: bundle)
        case .serviceFailed(let service?): String(localized: "Not edited: \(service) refused or didn't answer", bundle: bundle)
        case .serviceFailed(nil): String(localized: "Not edited: the AI service refused or didn't answer", bundle: bundle)
        case .emptyReply: String(localized: "Not edited: the reply was empty", bundle: bundle)
        case .factsNotKept: String(localized: "Not edited: the reply changed something you didn't ask for", bundle: bundle)
        case .replyCutOff: String(localized: "Not edited: the reply was cut off", bundle: bundle)
        case .timedOut, .modelStopped, .snippetNotKept, .notTranslated, .unknown: String(localized: "Not edited: the model couldn't finish", bundle: bundle)
        }
    }
}

/// An edit by voice: the take's text is the instruction, and what it returns replaces the selection, or goes in at the cursor when nothing is selected.
/// A dropped take cancels its processing: nothing more is read, sent or said.
struct DictationEditProcessor: TextPostProcessor {
    let target: DictationTarget?
    var busy = false
    var read: EditSelectionBox = EditSelectionBox()
    let selection: @Sendable () async -> EditSelection
    let run: @Sendable (DictationEditRequest) async -> DictationEditOutcome
    let editing: @Sendable (String) async -> Void
    let refused: @Sendable (String) async -> Void

    func process(_ text: String) async -> String {
        await processReporting(text).text
    }

    func processReporting(_ instruction: String) async -> ProcessedText {
        await editing(instruction)
        guard !busy else { return await refuse(DictationEditText.busy()) }
        guard target?.isSecure != true else { return await refuse(DictationEditText.secure()) }
        let selected: String?
        switch await selection() {
        case .secure: return await refuse(DictationEditText.secure())
        case .unreadable: return await refuse(DictationEditText.nothingSelected())
        case .none: selected = nil
        case .text(let text): selected = text
        }
        guard !Task.isCancelled else { return ProcessedText(text: "") }
        read.set(selected)
        let request = DictationEditRequest(instruction: instruction, selection: selected)
        switch await run(request) {
        case .refused(let message):
            return await refuse(message)
        case .edited(let text, _):
            guard !Task.isCancelled else { return ProcessedText(text: "") }
            let shaped = request.selection.map { DictationEdit.result(text, shapedLike: $0) } ?? text
            return ProcessedText(text: shaped, edit: DictationEdit(instruction: request.instruction, original: request.selection ?? ""))
        }
    }

    private func refuse(_ message: String) async -> ProcessedText {
        if !Task.isCancelled { await refused(message) }
        return ProcessedText(text: "")
    }
}

/// The selection an edit read, handed from its processor to its inserter.
final class EditSelectionBox: Sendable {
    private let state = OSAllocatedUnfairLock<String??>(initialState: nil)

    func set(_ selection: String?) { state.withLock { $0 = .some(selection) } }

    /// Nil until the processor read a selection; then the text it read, or nil inside for nothing selected.
    var value: String?? { state.withLock { $0 } }
}

/// Before the edit's text goes in, Accessibility is asked again: a selection that changed since it was read gets the text on the clipboard instead.
struct SelectionCheckingInserter: TextInserter {
    let base: any TextInserter
    let read: EditSelectionBox
    let current: @Sendable () async -> AXSelection
    var pasteboardName: NSPasteboard.Name = .general

    func insert(_ text: String) async throws {
        if case .some(let expected) = read.value, Self.changed(from: expected, to: await current()) {
            let name = pasteboardName
            await MainActor.run {
                let pasteboard = NSPasteboard(name: name)
                pasteboard.clearContents()
                pasteboard.setString(text, forType: .string)
            }
            throw TextInsertionError.selectionChanged
        }
        try await base.insert(text)
    }

    func textAsInserted(_ text: String) -> String { base.textAsInserted(text) }

    /// Only a clear answer counts: an app that can't say keeps the edit going in.
    static func changed(from expected: String?, to now: AXSelection) -> Bool {
        switch now {
        case .text(let text): text != expected
        case .none: expected != nil
        case .secure, .unknown: false
        }
    }
}

extension AppModel {
    /// The model an edit runs on follows the clean-up's pick; an online service the user picked for clean-up stands in when the text is too long for this Mac.
    func dictationEditRunner() -> @Sendable (DictationEditRequest) async -> DictationEditOutcome {
        let preferred = resolvedLanguageModelChoice(for: .dictationCleanup)
        let picked = languageModelSelection[.dictationCleanup]
        let cloud: LanguageModelProviderChoice? = picked.isRemote && preferred == picked ? picked : nil
        let language = dictationBaseLanguage()
        return { [weak self] request in
            guard let choice = request.model(preferred: preferred, cloud: cloud, budget: { TokenBudget(for: $0) }) else {
                return .refused(DictationEditText.tooLong(onMac: preferred == .onDevice))
            }
            guard let self else { return .refused(DictationEditText.failed(.unknown)) }
            do {
                let reply = try await request.reply(language: language) { try await self.editReply(to: $0, on: $1, choice: choice) }
                let text = reply.text.trimmingCharacters(in: .whitespacesAndNewlines)
                return text.isEmpty ? .refused(DictationEditText.failed(.emptyReply)) : .edited(text, doubts: reply.doubts)
            } catch is ReplyCutOff {
                return .refused(DictationEditText.failed(.replyCutOff))
            } catch let failure as DictationCleanupFailure {
                return .refused(DictationEditText.failed(failure))
            } catch {
                return .refused(DictationEditText.failed(await self.editFailure(choice, building: false)))
            }
        }
    }

    private func editReply(to prompt: Prompt, on input: String, choice: LanguageModelProviderChoice) async throws -> String {
        let model: any LanguageModel
        do {
            model = aiJobs.counted(try await makeLanguageModel(choice: choice, task: .dictationCleanup, instructions: prompt.instructions))
        } catch {
            throw editFailure(choice, building: true)
        }
        return try await PromptRunner.run(prompt, on: input, model: model)
    }

    private func editFailure(_ choice: LanguageModelProviderChoice, building: Bool) -> DictationCleanupFailure {
        guard choice == .onDevice else { return .serviceFailed(service: languageModelServiceName(for: choice)) }
        return building ? .modelUnavailable : .modelStopped
    }

    /// The insertion a take into `target` uses: typed or pasted as the app's workflow says.
    nonisolated static func dictationInserter(
        for target: DictationTarget?, workflows: [String: [DictationWorkflow]], pasteDelay: Int, keepsHistory: Bool
    ) -> TargetedTextInserter {
        let resolved = DictationWorkflowMap.resolve(in: workflows, bundleID: target?.bundleID, url: target?.url)
        let typed = (resolved.insertion ?? defaultDictationInsertion(forBundleID: target?.bundleID)) == .keystroke
        let base: any TextInserter = typed
            ? KeystrokeTextInserter(flattensLineBreaks: isTerminal(target?.bundleID))
            : ClipboardPasteInserter(restoreDelay: ClipboardPasteInserter.restoreDelay(forBundleID: target?.bundleID))
        return TargetedTextInserter(
            base: base, target: target, pasteDelayMs: typed ? 0 : pasteDelay,
            historyKeepsText: keepsHistory && target?.isSecure != true
        )
    }

    /// A press marked as an edit: no audio kept, no Return pressed, and the edit's processor in place of the clean-up.
    func editPressConfiguration(_ configuration: DictationPipelineConfiguration) -> DictationPipelineConfiguration {
        var configuration = configuration
        configuration.keepsAudio = false
        let workflows = configuration.workflows
        let pasteDelay = max(0, min(2000, settings.dictationPasteDelayMs))
        let keepsHistory = dictationHistoryIsOn
        let run = dictationEditRunner()
        let reader = editSelectionReader
        let check = editSelectionCheck
        let busy = dictationController.state == .transcribing
        let controller = dictationController
        let editing: @Sendable (String) async -> Void = { [weak controller] in await controller?.noteEditing($0) }
        let refused: @Sendable (String) async -> Void = { [weak controller] in await controller?.noteEditRefused($0) }
        configuration.bind = { target in
            let box = EditSelectionBox()
            let processor = DictationEditProcessor(
                target: target, busy: busy, read: box, selection: { await reader(target?.processID) }, run: run,
                editing: editing, refused: refused
            )
            let inserter = SelectionCheckingInserter(
                base: Self.dictationInserter(for: target, workflows: workflows, pasteDelay: pasteDelay, keepsHistory: keepsHistory),
                read: box, current: { await check(target?.processID) }
            )
            return DictationTakeBinding(postProcessor: processor, inserter: inserter)
        }
        return configuration
    }

    /// Runs a saved prompt on the text selected in the app in front and puts the result in its place, with no speech.
    func applyPromptToSelection(id: String) {
        guard features.isEnabled(.dictation),
              let prompt = (Prompt.selectionBuiltIns + cachedDictationUserPrompts).first(where: { $0.id.uuidString == id }) else { return }
        let name = prompt.displayName()
        dictationController.runSelectionEdit(named: name) { [weak self] in
            await self?.editSelection(with: prompt, named: name) ?? .refused(DictationEditText.failed(.unknown))
        }
    }

    private func editSelection(with prompt: Prompt, named name: String) async -> SelectionEditResult {
        guard let target = await DictationController.readTarget(workflows: dictationWorkflows()),
              target.processID != ProcessInfo.processInfo.processIdentifier else {
            return .refused(DictationEditText.nothingSelected())
        }
        guard !target.isSecure else { return .refused(DictationEditText.secure()) }
        let selected: String
        switch await editSelectionReader(target.processID) {
        case .secure: return .refused(DictationEditText.secure())
        case .none, .unreadable: return .refused(DictationEditText.nothingSelected())
        case .text(let text): selected = text
        }
        let request = DictationEditRequest(prompt: prompt, selection: selected)
        let result: String, note: String?
        switch await dictationEditRunner()(request) {
        case .refused(let message): return .refused(message)
        case .edited(let text, let doubts): (result, note) = (DictationEdit.result(text, shapedLike: selected), DictationEditText.check(doubts))
        }
        guard !Task.isCancelled else { return .cancelled }
        let inserter: any TextInserter = mode == .test
            ? CapturingTextInserter()
            : Self.dictationInserter(
                for: target, workflows: dictationWorkflows(), pasteDelay: max(0, min(2000, settings.dictationPasteDelayMs)),
                keepsHistory: dictationHistoryIsOn
            )
        let outcome: DictationOutcome
        do {
            try await inserter.insert(result)
            outcome = .inserted
        } catch {
            outcome = .onClipboard(reason: error.localizedDescription)
        }
        _ = recordDictationTake(DictationTakeReport(
            endedAt: Date(), duration: 0, target: target, rawText: name, finalText: result, outcome: outcome,
            details: DictationTakeDetails(), edit: DictationEdit(instruction: name, original: selected)
        ))
        if case .onClipboard(let reason) = outcome { return .copied(FailureText.reason(reason)) }
        return .edited(original: selected, note: note)
    }
}

/// How a saved prompt run on the selection from the dictation menu ended.
enum SelectionEditResult: Equatable, Sendable {
    /// With what to look at in the new text, when something in it is in doubt.
    case edited(original: String, note: String?)
    case refused(String)
    case copied(String)
    case cancelled
}
