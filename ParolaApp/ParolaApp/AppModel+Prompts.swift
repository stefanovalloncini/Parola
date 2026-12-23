import Foundation
import SwiftUI
import ParolaCore

extension AppModel {

    enum PromptFailure {
        case prompt
        case actionItems
        case chapterExtraction
        case chapterGeneration
    }

    nonisolated static func promptFailureMessage(_ kind: PromptFailure, error: Error, bundle: Bundle = .main) -> String {
        let reason = FailureText.message(for: error, bundle: bundle)
        switch kind {
        case .prompt:
            return String(localized: "Prompt failed: \(reason)", bundle: bundle)
        case .actionItems:
            return String(localized: "Action item extraction failed: \(reason)", bundle: bundle)
        case .chapterExtraction:
            return String(localized: "Chapter extraction failed: \(reason)", bundle: bundle)
        case .chapterGeneration:
            return String(localized: "Chapter generation failed: \(reason)", bundle: bundle)
        }
    }

    var isRunningPrompt: Bool { aiJobs.isRunning(.prompt, for: selectedEntryID) }
    var isExtractingActionItems: Bool { aiJobs.isRunning(.actionItems, for: selectedEntryID) }
    var isExtractingChapters: Bool { aiJobs.isRunning(.chapters, for: selectedEntryID) }

    /// Stops the run of `kind` for the transcript on screen; what it would have written never lands.
    func stopAIRun(_ kind: AIJobRegistry.Kind) {
        aiJobs.cancel(kind, for: selectedEntryID)
    }

    func runPrompt(_ prompt: Prompt) {
        guard features.isEnabled(.ai), let transcript else { return }
        let budget = tokenBudget(for: .prompts)
        let features = features
        startPromptJob(named: prompt.displayName(), failure: .prompt) { [weak self] in
            try await PromptRunner.answer(prompt, on: transcript, budget: budget, features: features) { [weak self] instructions in
                guard let self else { throw CancellationError() }
                return try await self.makeLanguageModel(for: .prompts, instructions: instructions, about: transcript)
            }
        }
    }

    /// A transcript with chapters lists those, as YouTube reads them, without a model run; one without asks the model.
    func generateYouTubeChapters() {
        guard features.isEnabled(.ai), let transcript else { return }
        if !smartChapters.isEmpty {
            aiJobs.cancel(.prompt, for: selectedEntryID)
            promptOutput = PromptOutput(promptName: String(localized: "YouTube Chapters"), text: YouTubeChapters.lines(from: smartChapters))
            return
        }
        let budget = tokenBudget(for: .summary)
        startPromptJob(named: String(localized: "YouTube Chapters"), failure: .chapterGeneration) { [weak self] in
            guard let self else { throw CancellationError() }
            let model = try await self.makeLanguageModel(for: .summary, instructions: nil, about: transcript)
            return PromptRunner.Answer(text: try await YouTubeChapters.generate(for: transcript, model: model, budget: budget))
        }
    }

    /// A prompt's answer is shown, not saved: over its transcript, or, once the person went elsewhere, behind a notice that leads back to it.
    private func startPromptJob(
        named name: String,
        failure: PromptFailure,
        work: @escaping @Sendable () async throws -> PromptRunner.Answer
    ) {
        let entryID = selectedEntryID
        let artifacts = derivedArtifactsGeneration
        let waiting = sideWork.begin(String(localized: "Working on “\(name)”…"), holdsQuit: false) { [weak self] in
            guard let self else { return }
            // Asked for before its transcript was saved, the run belongs to the entry it was saved as.
            aiJobs.cancel(.prompt, for: entryID ?? selectedEntryID)
        }
        let started = aiJobs.start(
            .prompt,
            for: entryID,
            work: work,
            land: { [weak self] answer, entryID in
                guard let self else { return }
                show(PromptOutput(promptName: name, text: answer.text, unsaid: answer.unsaid), of: entryID, askedAt: artifacts)
            },
            fail: { [weak self] error, entryID in
                guard let self else { return }
                let reason = Self.promptFailureMessage(failure, error: error)
                if isOnScreen(entryID, askedAt: artifacts) {
                    promptOutput = PromptOutput(promptName: name, text: "", failure: AIFailure(reason, from: error))
                } else {
                    noteAIFailure(reason, of: entryID)
                }
                refreshAIAvailability()
            },
            ended: { [weak self] in self?.sideWork.end(waiting) }
        )
        if started == nil { sideWork.end(waiting) } else { promptOutput = nil }
    }

    private func show(_ answer: PromptOutput, of entryID: LibraryEntry.ID?, askedAt artifacts: Int) {
        guard !isOnScreen(entryID, askedAt: artifacts) else {
            promptOutput = answer
            return
        }
        guard let entryID, let entry = libraryEntry(id: entryID) else { return }
        show(.answerReady(answer, of: entryID, titled: LibraryEntryDisplay.listTitle(for: entry, showsAITitle: settings.showAITitles)))
    }

    /// An AI job the person asked for failed after they went to another page, where its own place to say so can't be seen.
    func noteAIFailure(_ reason: String, of entryID: LibraryEntry.ID?) {
        guard let entryID, let entry = libraryEntry(id: entryID) else { return }
        show(ExportNotice(
            message: reason, failures: [], folder: nil, tone: .failure,
            actions: [ExportNotice.Action(title: String(localized: "Open"), handler: .openEntry(entryID))],
            detail: LibraryEntryDisplay.listTitle(for: entry, showsAITitle: settings.showAITitles)
        ))
    }

    func extractActionItems() {
        guard features.isEnabled(.ai), let transcript else { return }
        guard let prompt = Prompt.builtIns.first(where: { $0.name == "Action items" }) else { return }
        let entryID = selectedEntryID
        let artifacts = derivedArtifactsGeneration
        let budget = tokenBudget(for: .prompts)
        let features = features
        let started = aiJobs.start(
            .actionItems,
            for: entryID,
            work: { [weak self] in
                guard let self else { throw CancellationError() }
                let model = try await self.makeLanguageModel(for: .prompts, instructions: prompt.instructions, about: transcript)
                let result = try await PromptRunner.run(
                    prompt, on: transcript, model: model, budget: budget, answer: .brief, features: features
                )
                return ActionItemParser.parse(result)
            },
            land: { [weak self] items, entryID in
                await self?.landActionItems(items, of: transcript, for: entryID, askedAt: artifacts)
            },
            fail: { [weak self] error, entryID in
                guard let self else { return }
                let reason = Self.promptFailureMessage(.actionItems, error: error)
                if isOnScreen(entryID, askedAt: artifacts) { actionItemsError = reason } else { noteAIFailure(reason, of: entryID) }
                refreshAIAvailability()
            }
        )
        if started != nil { actionItemsError = nil }
    }

    /// The items name the speakers as `asked` did, so they take the names given since.
    private func landActionItems(_ found: [ActionItem], of asked: Transcript, for entryID: LibraryEntry.ID?, askedAt artifacts: Int) async {
        var notSaved: (any Error)?
        defer { if let notSaved, let entryID { noteNotSaved(notSaved, of: entryID) } }
        if let entryID {
            let shown = isOnScreen(entryID, askedAt: artifacts) ? transcript : nil
            do {
                try await library.mutateTranscript(for: entryID, reindex: false) { stored in
                    let renames = (shown ?? stored).speakerRenames(since: asked)
                    stored.actionItems = found.map { $0.renamingAssignee(renames) }
                    stored.clearStaleAfterTrim(.actionItems)
                }
            } catch {
                ParolaLog.error(.library, "action items could not be saved to the library", [.error: .error(error)])
                notSaved = error
            }
        }
        guard isOnScreen(entryID, askedAt: artifacts) else { return }
        let before = aiResultsSnapshot
        let renames = transcript?.speakerRenames(since: asked) ?? [:]
        let items = found.map { $0.renamingAssignee(renames) }
        actionItems = items
        transcript?.actionItems = items
        transcript?.clearStaleAfterTrim(.actionItems)
        if let before, !(before.actionItems ?? []).isEmpty {
            registerAIResultsUndo(String(localized: "Find Action Items"), fields: [.actionItems], before: before)
        }
    }

    func clearActionItems() {
        aiJobs.cancel(.actionItems, for: selectedEntryID)
        actionItems = []
        guard let before = aiResultsSnapshot, before.actionItems != nil else { return }
        transcript?.actionItems = nil
        transcript?.clearStaleAfterTrim(.actionItems)
        if !(before.actionItems ?? []).isEmpty {
            registerAIResultsUndo(String(localized: "Clear Action Items"), fields: [.actionItems], before: before)
        }
        guard let entryID = selectedEntryID else { return }
        Task { [weak self, library] in
            do {
                try await library.setActionItems(nil, for: entryID)
            } catch {
                self?.noteNotSaved(error, of: entryID)
            }
        }
    }

    /// Drops LLM output and undo history tied to the previous transcript. Call wherever a different transcript installs;
    /// an undo or redo step that installs one keeps the history it is part of.
    func clearDerivedArtifacts(keepingUndo: Bool = false) {
        // Whole stack, not just our target: field-editor typing undo shares the window's manager and is stale context too.
        if !keepingUndo { undoManager?.removeAllActions() }
        // Segment ids are positions, not identities, so a reveal left over from the last transcript would hold an unrelated line in the next one.
        pendingRevealSegmentID = nil
        if editingSegmentNote != nil { editingSegmentNote = nil }
        if selectedEntryID == nil { closeSheetsOfOpenTranscript() }
        derivedArtifactsGeneration &+= 1
        aiJobs.cancelUnsaved()
        if promptOutput != nil { promptOutput = nil }
        if !actionItems.isEmpty { actionItems = [] }
        if !smartChapters.isEmpty { smartChapters = [] }
        if renamingChapterID != nil { renamingChapterID = nil }
        if !inspectorOutline.isEmpty { inspectorOutline = [] }
        if actionItemsError != nil { actionItemsError = nil }
        if chaptersError != nil { chaptersError = nil }
        if summaryError != nil { summaryError = nil }
        if cardMetadataNote != nil { cardMetadataNote = nil }
    }

    /// The one way a stored document takes over the pane: drop what the last transcript derived, then adopt what this one saved.
    func installStoredTranscript(_ stored: Transcript, keepingUndo: Bool = false) {
        if selectedEntryID == nil { readAloud.entryRemoved(Self.unsavedReadingID) }
        clearDerivedArtifacts(keepingUndo: keepingUndo)
        transcript = stored
        adoptSavedChapters()
        if let saved = stored.actionItems, !saved.isEmpty { actionItems = saved }
    }

    /// A subtitles fetch brings no bundle and no media, so this swap is the whole handover: no entry, and the same seam a stored document takes.
    func installFetchedSubtitles(_ fetched: Transcript) {
        selectedEntryID = nil
        installStoredTranscript(fetched)
    }

    /// Call after the transcript installs — `clearDerivedArtifacts()` runs before it, and Chapters reads runtime state only.
    func adoptSavedChapters() {
        let saved = transcript?.chapterList ?? []
        if smartChapters != saved { smartChapters = saved }
    }

    /// Chapters keep a place of their own, so an entry without a summary keeps them; a summary gets a copy, where exports read them.
    func persistChapters(_ chapters: [Chapter]) {
        guard installChapters(chapters), let entryID = selectedEntryID else { return }
        Task { [weak self, library] in
            do {
                try await library.setChapters(chapters, for: entryID)
            } catch {
                self?.noteNotSaved(error, of: entryID)
            }
        }
    }

    /// Puts the chapters on the transcript on screen, and on its summary's copy; false when nothing changed.
    @discardableResult
    private func installChapters(_ chapters: [Chapter]) -> Bool {
        guard var updated = transcript else { return false }
        updated.chapters = chapters
        updated.summary?.chapters = chapters
        guard updated != transcript else { return false }
        transcript = updated
        return true
    }

    /// Re-reads whether Apple Intelligence can serve a request, so AI affordances can gate on it
    /// before the user clicks. Safe to call from `.task` — it doesn't load the model.
    @discardableResult
    func refreshAIAvailability() -> Task<Void, Never>? {
        guard features.isEnabled(.ai) else { return nil }
        return Task { [weak self] in
            let availability = await LanguageModelFactory.onDeviceAvailability()
            self?.aiUnavailableReason = availability.reason.map { FailureText.reason($0) }
        }
    }

    func extractSmartChapters() {
        guard features.isEnabled(.ai), let transcript else { return }
        let entryID = selectedEntryID
        let artifacts = derivedArtifactsGeneration
        let budget = tokenBudget(for: .summary)
        let started = aiJobs.start(
            .chapters,
            for: entryID,
            work: { [weak self] in
                guard let self else { throw CancellationError() }
                let model = try await self.makeLanguageModel(for: .summary, instructions: nil, about: transcript)
                return try await SmartChapters.generate(for: transcript, model: model, budget: budget)
            },
            land: { [weak self] chapters, entryID in
                await self?.landChapters(chapters, for: entryID, askedAt: artifacts)
            },
            fail: { [weak self] error, entryID in
                guard let self else { return }
                let reason = Self.promptFailureMessage(.chapterExtraction, error: error)
                if isOnScreen(entryID, askedAt: artifacts) { chaptersError = reason } else { noteAIFailure(reason, of: entryID) }
                refreshAIAvailability()
            }
        )
        if started != nil { chaptersError = nil }
    }

    private func landChapters(_ chapters: [Chapter], for entryID: LibraryEntry.ID?, askedAt artifacts: Int) async {
        var notSaved: (any Error)?
        defer { if let notSaved, let entryID { noteNotSaved(notSaved, of: entryID) } }
        if let entryID {
            do {
                try await library.setChapters(chapters, for: entryID)
            } catch {
                ParolaLog.error(.library, "chapters could not be saved to the library", [.error: .error(error)])
                notSaved = error
            }
        }
        guard isOnScreen(entryID, askedAt: artifacts) else { return }
        let before = aiResultsSnapshot
        smartChapters = chapters
        installChapters(chapters)
        if let before, !(before.chapters ?? []).isEmpty {
            registerAIResultsUndo(String(localized: "Regenerate Chapters"), fields: [.chapters], before: before)
        }
    }

    func clearSmartChapters() {
        aiJobs.cancel(.chapters, for: selectedEntryID)
        let before = aiResultsSnapshot
        smartChapters = []
        persistChapters([])
        if let before, !(before.chapters ?? []).isEmpty {
            registerAIResultsUndo(String(localized: "Clear Chapters"), fields: [.chapters], before: before)
        }
    }

    /// Writes the card title and one-line summary for a saved entry, honoring the generation toggle.
    /// Best-effort: a failure leaves its reason under Regenerate. Returns the written metadata, or nil when skipped or failed.
    @discardableResult
    func generateCardMetadata(for id: LibraryEntry.ID, transcript: Transcript) async -> CardMetadata? {
        guard settings.generatesCardMetadata else { return nil }
        let run = await runCardMetadata(for: id, transcript: transcript, freshWording: false)
        recordCardFailure(run, for: id)
        return run.outcome.written
    }

    /// An explicit user request from the inspector's Details: bypasses the generation toggle, still needs the AI feature.
    func regenerateCardMetadata() {
        guard let id = selectedEntryID, let transcript, cardMetadataRuns[id] == nil else { return }
        Task { [weak self] in await self?.regenerateCardMetadata(for: id, transcript: transcript) }
    }

    /// The same explicit request, aimed at a named entry: what the bridge's `force` routes to. One run per entry; a second does nothing.
    @discardableResult
    func regenerateCardMetadata(for id: LibraryEntry.ID, transcript: Transcript) async -> CardMetadata? {
        guard cardMetadataRuns[id] == nil else { return nil }
        beginCardMetadataRun(for: id)
        defer { endCardMetadataRun(for: id) }
        cardMetadataNote = nil
        let before = libraryEntry(id: id)
        let clock = clock
        // Nothing queues behind a press, so it waits twice as long as a card in the queue.
        let run = await AsyncTimeout.run(cardMetadataTimeout * 2, clock: clock) { [weak self] in
            await self?.runCardMetadata(for: id, transcript: transcript, freshWording: true, previousTitle: before?.aiTitle) ?? CardMetadataRun(outcome: .skipped)
        } ?? CardMetadataRun(outcome: .failed)
        recordCardFailure(run, for: id)
        reportRegeneration(run, for: id, before: before)
        return run.outcome.written
    }

    var isWritingCardMetadata: Bool {
        selectedEntryID.map { cardMetadataRuns[$0] != nil } ?? false
    }

    var cardMetadataNoteOnScreen: CardMetadataNote? {
        guard let note = cardMetadataNote, note.entryID == selectedEntryID else { return nil }
        return note
    }

    var cardFailureOnScreen: String? {
        selectedEntryID.flatMap { cardFailures[$0] }
    }

    func recordCardFailure(_ run: CardMetadataRun, for id: LibraryEntry.ID) {
        guard Self.cardFailureIsWorthNoting(run.outcome, error: run.error) else { return }
        cardFailures[id] = Self.cardMetadataNote(for: id, after: run.error).text
    }

    /// A run that wrote nothing for a reason the person can act on or should know: not a short transcript, a Mac without the model, or a cancelled press.
    nonisolated static func cardFailureIsWorthNoting(_ outcome: CardMetadataOutcome, error: (any Error)?) -> Bool {
        if error is CancellationError { return false }
        switch outcome {
        case .written: return false
        case .failed: return true
        case .skipped: return error.map(LanguageModelFactory.isDeclined) ?? false
        }
    }

    /// Counted, so a card in the queue and a press on the same entry can overlap without one clearing the other's spinner.
    func beginCardMetadataRun(for id: LibraryEntry.ID) {
        cardMetadataRuns[id, default: 0] += 1
    }

    func endCardMetadataRun(for id: LibraryEntry.ID) {
        guard let count = cardMetadataRuns[id] else { return }
        cardMetadataRuns[id] = count > 1 ? count - 1 : nil
    }

    /// The line under Regenerate title and summary: what a press came to when the text on screen doesn't say.
    struct CardMetadataNote: Equatable {
        enum Tone: Equatable {
            case problem
            case info
        }

        let entryID: LibraryEntry.ID
        let tone: Tone
        let text: String
    }

    struct CardMetadataRun: Sendable {
        var outcome: CardMetadataOutcome
        var error: (any Error)?
    }

    private func reportRegeneration(_ run: CardMetadataRun, for id: LibraryEntry.ID, before: LibraryEntry?) {
        guard selectedEntryID == id else { return }
        switch run.outcome {
        case .written(let meta):
            let repeated = before?.aiTitle == meta.title && before?.shortSummary == meta.summary
            let text = repeated ? String(localized: "Same title and summary as before.") : String(localized: "Title and summary updated.")
            cardMetadataNote = CardMetadataNote(entryID: id, tone: .info, text: text)
        case .skipped, .failed:
            guard !(run.error is CancellationError) else { return }
            cardMetadataNote = Self.cardMetadataNote(for: id, after: run.error)
        }
    }

    nonisolated static func cardMetadataNote(for id: LibraryEntry.ID, after error: (any Error)?, bundle: Bundle = .main) -> CardMetadataNote {
        switch error {
        case let failure as CardMetadataService.Failure where failure == .tooShort:
            return CardMetadataNote(entryID: id, tone: .info, text: FailureText.message(for: failure, bundle: bundle))
        case let failure as LanguageModelFactory.Failure:
            return CardMetadataNote(entryID: id, tone: .problem, text: FailureText.message(for: failure, bundle: bundle))
        case let failure as CloudLLMError:
            return CardMetadataNote(entryID: id, tone: .problem, text: FailureText.message(for: failure, bundle: bundle))
        case let failure as ReplyCutOff:
            return CardMetadataNote(entryID: id, tone: .problem, text: FailureText.message(for: failure, bundle: bundle))
        case let failure as OllamaError:
            return CardMetadataNote(entryID: id, tone: .problem, text: FailureText.message(for: failure, bundle: bundle))
        case let error? where LanguageModelFactory.isDeclined(error):
            let text = String(localized: "Apple Intelligence wouldn't write a title and summary for this transcript.", bundle: bundle)
            return CardMetadataNote(entryID: id, tone: .problem, text: text)
        default:
            if let error, let reason = FailureText.appleIntelligence(error, bundle: bundle) {
                return CardMetadataNote(entryID: id, tone: .problem, text: reason)
            }
            let text = String(localized: "Couldn't write a title and summary. Try again.", bundle: bundle)
            return CardMetadataNote(entryID: id, tone: .problem, text: text)
        }
    }

    /// Blank custom prompts fall back to the built-in instructions instead of being sent as empty text.
    static func resolvedPrompt(_ raw: String) -> String? {
        raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : raw
    }

    enum CardMetadataOutcome: Sendable {
        case written(CardMetadata)
        /// Nothing a second try could change: the AI feature is off, the transcript is too short or the model declined it.
        case skipped
        case failed

        var written: CardMetadata? {
            if case .written(let meta) = self { return meta }
            return nil
        }
    }

    func runCardMetadata(
        for id: LibraryEntry.ID,
        transcript: Transcript,
        freshWording: Bool,
        previousTitle: String? = nil
    ) async -> CardMetadataRun {
        guard features.isEnabled(.ai) else { return CardMetadataRun(outcome: .skipped) }
        if let cardMetadataOperation {
            guard let meta = await cardMetadataOperation(transcript), meta.isComplete else { return CardMetadataRun(outcome: .failed) }
            guard !Task.isCancelled else { return CardMetadataRun(outcome: .failed) }
            if let entry = try? await library.setCardMetadata(aiTitle: meta.title, shortSummary: meta.summary, for: id) {
                landCardMetadata(entry)
            }
            cardFailures[id] = nil
            return CardMetadataRun(outcome: .written(meta))
        }
        let prompts = CardMetadataPrompts(
            title: Self.resolvedPrompt(settings.customTitlePrompt),
            summary: Self.resolvedPrompt(settings.customSummaryPrompt)
        )
        var taskModel: (@Sendable (String?) async throws -> any LanguageModel)?
        if let make = summaryModelMaker(for: .cardMetadata) { taskModel = { try await make($0, transcript) } }
        do {
            let meta = try await CardMetadataService.generate(
                for: transcript,
                prompts: prompts,
                features: features,
                freshWording: freshWording,
                previousTitle: previousTitle,
                makeModel: taskModel
            )
            // A run the timeout gave up on must not land on top of a manual regenerate.
            guard !Task.isCancelled, meta.isComplete else { return CardMetadataRun(outcome: .failed) }
            landCardMetadata(try await library.setCardMetadata(aiTitle: meta.title, shortSummary: meta.summary, for: id))
            cardFailures[id] = nil
            return CardMetadataRun(outcome: .written(meta))
        } catch {
            let outcome = Self.cardOutcome(after: error, modelOutOfReach: LanguageModelFactory.onDeviceIsOutOfReach())
            if Self.cardFailureIsWorthNoting(outcome, error: error) {
                ParolaLog.notice(.ai, "card metadata skipped", [.error: .error(error)])
            }
            return CardMetadataRun(outcome: outcome, error: error)
        }
    }

    /// Only a failure a later try could change is worth one: not a short transcript, a Mac the model can't run on, or a card the model declined.
    nonisolated static func cardOutcome(after error: any Error, modelOutOfReach: Bool) -> CardMetadataOutcome {
        if let failure = error as? CardMetadataService.Failure, failure == .tooShort || failure == .featureDisabled {
            return .skipped
        }
        if error is LanguageModelFactory.Failure, modelOutOfReach { return .skipped }
        if LanguageModelFactory.isDeclined(error) { return .skipped }
        return .failed
    }

    private func landCardMetadata(_ entry: LibraryEntry) {
        let landing = Self.landingSignposter.beginInterval("card")
        landLibraryEntry(entry)
        Self.landingSignposter.endInterval("card", landing)
    }
}

private extension CardMetadata {
    /// Writing half a card would wipe the half the entry already has.
    var isComplete: Bool { !title.isEmpty && !summary.isEmpty }
}
