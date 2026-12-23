import Foundation
import ParolaCore

extension AppModel {
    var isSummarising: Bool { aiJobs.isRunning(.summary, for: selectedEntryID) }

    func summariseTranscript(options: SummaryOptions? = nil) {
        guard let transcript else { return }
        startSummary(
            for: selectedEntryID, transcript: transcript, options: options ?? settings.summaryOptions, summarise: makeSummariser(), wasAsked: true
        )
    }

    /// The one way a summary starts: it lands on `entryID` whatever is on screen by then (nil: an unsaved transcript).
    @discardableResult
    func summarise(entry entryID: LibraryEntry.ID?, transcript: Transcript, options: SummaryOptions? = nil) -> Task<Summary, any Error>? {
        startSummary(for: entryID, transcript: transcript, options: options ?? settings.summaryOptions, summarise: makeSummariser())
    }

    /// One that starts by itself after a transcription fails quietly when its transcript isn't on screen; one the person asked for says so anywhere.
    @discardableResult
    private func startSummary(
        for entryID: LibraryEntry.ID?,
        transcript: Transcript,
        options: SummaryOptions,
        summarise: @escaping @Sendable (Transcript, SummaryOptions) async throws -> Summary,
        wasAsked: Bool = false
    ) -> Task<Summary, any Error>? {
        guard features.isEnabled(.ai) else { return nil }
        let artifacts = derivedArtifactsGeneration
        if entryID == selectedEntryID { summaryError = nil }
        return aiJobs.start(
            .summary,
            for: entryID,
            work: { [library] in
                // Asked of the library itself: a take that just landed isn't in the shown list yet.
                let category = options.style == .automatic ? await library.list().first { $0.id == entryID }?.category : nil
                return try await summarise(transcript, options.settled(for: transcript, recordedAs: category))
            },
            land: { [weak self] summary, entryID in
                await self?.landSummary(summary, of: transcript, for: entryID, askedAt: artifacts)
            },
            fail: { [weak self] error, entryID in
                guard let self else { return }
                let message = FailureText.cardMessage(for: error)
                let said = String(localized: "Couldn't Generate a Summary") + ". " + message
                if isOnScreen(entryID, askedAt: artifacts) {
                    summaryError = message
                    if appIsActive() { announce(said, priority: .high) }
                } else if wasAsked {
                    noteAIFailure(said, of: entryID)
                }
                refreshAIAvailability()
            }
        )
    }

    /// The autostart rule for a run that just landed: a transcript long enough gets a summary when the setting is on.
    func applyAutostartSummary(to entryID: LibraryEntry.ID, transcript: Transcript) {
        guard settings.autostartSummary, features.isEnabled(.ai),
              transcript.textHasAtLeast(characters: CardMetadataService.minimumCharacters)
        else { return }
        summarise(entry: entryID, transcript: transcript)
    }

    /// Disk first, then the pane if the entry is on screen by then, so an open racing the landing can't keep a copy without it.
    /// A chapter list the transcript already has is kept: a summary's chapters only fill an empty one, and Regenerate Chapters replaces it.
    /// The tasks name the speakers as `asked` did, so they take the names given since.
    private func landSummary(_ summary: Summary, of asked: Transcript, for entryID: LibraryEntry.ID?, askedAt artifacts: Int) async {
        var notSaved: (any Error)?
        // Last, so that its Retry holds what this puts on screen.
        defer { if let notSaved, let entryID { noteNotSaved(notSaved, of: entryID) } }
        if let entryID {
            // The open transcript can hold a rename its save hasn't written yet.
            let shown = isOnScreen(entryID, askedAt: artifacts) ? transcript : nil
            do {
                let saved = try await library.mutateTranscript(for: entryID) {
                    $0.install(summary: summary.renamingOwners((shown ?? $0).speakerRenames(since: asked)), keepingChapters: true)
                }
                queueSummaryExport(saved.summary ?? summary, of: entryID)
            } catch {
                ParolaLog.error(.library, "summary could not be saved to the library", [.error: .error(error)])
                notSaved = error
            }
        }
        guard isOnScreen(entryID, askedAt: artifacts) else { return }
        let before = aiResultsSnapshot
        let renames = transcript?.speakerRenames(since: asked) ?? [:]
        transcript?.install(summary: summary.renamingOwners(renames), keepingChapters: true)
        adoptSavedChapters()
        if notSaved == nil, appIsActive() { announce(String(localized: "Summary ready.")) }
        guard let before else { return }
        let replacedSummary = before.summary.map { !$0.text.isEmpty } ?? false
        let replacedChapters = !(before.chapters ?? []).isEmpty && before.chapters != transcript?.chapters
        if replacedSummary || replacedChapters {
            registerAIResultsUndo(String(localized: "Regenerate Summary"), fields: [.summary, .chapters], before: before)
        }
    }

    /// Whether a run's transcript is on screen: the same entry, or for an unsaved one the same install.
    func isOnScreen(_ entryID: LibraryEntry.ID?, askedAt artifacts: Int) -> Bool {
        guard let entryID else { return selectedEntryID == nil && derivedArtifactsGeneration == artifacts }
        return entryID == selectedEntryID
    }

    /// Writes a summary with the model `task` is set to, labelled with that model.
    func makeSummariser(for task: LanguageModelTask = .summary) -> @Sendable (Transcript, SummaryOptions) async throws -> Summary {
        let makeModel = summaryModelMaker(for: task)
        let budget = tokenBudget(for: task)
        let provider = languageModelLabel(for: task)
        let summarise = summariseOperation ?? { [features] transcript, options in
            guard let makeModel else {
                return try await SummaryService(budget: budget, features: features).summarise(transcript, options: options)
            }
            return try await SummaryService(budget: budget, features: features, makeModel: { try await makeModel($0, transcript) })
                .summarise(transcript, options: options)
        }
        return { transcript, options in
            var summary = try await summarise(transcript, options)
            summary.provider = provider
            return summary
        }
    }

    /// What a long chat condenses around: the entry's summary, the summary run already writing it, or a new one.
    func chatDigest(for entryID: LibraryEntry.ID?, transcript: Transcript) -> @Sendable () async throws -> Summary {
        { [weak self] in
            guard let self else { throw CancellationError() }
            return try await self.summaryForChat(entryID: entryID, transcript: transcript)
        }
    }

    private func summaryForChat(entryID: LibraryEntry.ID?, transcript: Transcript) async throws -> Summary {
        if entryID == selectedEntryID, let shown = self.transcript?.summary, !shown.text.isEmpty { return shown }
        let run = aiJobs.running(.summary, for: entryID, as: Summary.self) ?? startSummary(
            for: entryID,
            transcript: transcript,
            options: settings.summaryOptions,
            summarise: makeSummariser(for: digestTask)
        )
        guard let run else { throw CancellationError() }
        return try await run.value
    }

    /// The summary model writes the digest, unless it would take the transcript somewhere the chat's model doesn't.
    var digestTask: LanguageModelTask {
        resolvedLanguageModelChoice(for: .summary).isRemote == resolvedLanguageModelChoice(for: .chat).isRemote ? .summary : .chat
    }

    /// The bridge's write path for the saved options, so it goes through a seam like its four
    /// JSON-backed siblings; the options column binds to the property directly.
    func setSummaryOptions(_ options: SummaryOptions) {
        guard options != settings.summaryOptions else { return }
        settings.summaryOptions = options
    }

    func clearSummary() {
        aiJobs.cancel(.summary, for: selectedEntryID)
        guard let before = aiResultsSnapshot, before.summary != nil else { return }
        transcript?.removeSummary()
        registerAIResultsUndo(String(localized: "Clear Summary"), fields: [.summary], before: before)
        adoptSavedChapters()
        summaryError = nil
        if let entryID = selectedEntryID {
            let chapters = transcript?.chapters
            Task { [weak self, library] in
                do {
                    try await library.setSummary(nil, chapters: chapters, for: entryID)
                } catch {
                    self?.noteNotSaved(error, of: entryID)
                }
            }
        }
    }

    // MARK: - Transcript pane mode

    enum TranscriptPaneMode: String, CaseIterable, Sendable {
        case transcript, summary, chat, notes
    }

    /// The toolbar picker's tabs: Notes only for an entry that has some, or while it is open to write the first.
    var offeredPaneModes: [TranscriptPaneMode] {
        if runIsOnScreen { return features.isEnabled(.ai) ? [.transcript, .summary, .chat] : [.transcript] }
        return TranscriptPaneMode.allCases.filter { mode in
            guard mode == .notes else { return canShow(mode) }
            return canShow(mode) && (transcriptPaneMode == .notes || !selectedEntryTakeNotes.isEmpty)
        }
    }

    /// ⌥⌘1/2/3/4 and the toolbar picker: the transcript has to be on screen, `.summary`/`.chat` need the AI feature, and `.notes` a saved entry.
    func canShow(_ mode: TranscriptPaneMode) -> Bool {
        transcriptIsOnScreen && paneCanHold(mode)
    }

    /// Every mode needs a transcript; `.summary`/`.chat` also need the AI feature, and `.notes` an entry to keep them in.
    private func paneCanHold(_ mode: TranscriptPaneMode) -> Bool {
        switch mode {
        case .transcript: return hasTranscript
        case .summary, .chat: return hasTranscript && features.isEnabled(.ai)
        case .notes: return hasTranscript && selectedEntryID != nil
        }
    }

    /// The one entry point for switching modes: the toolbar picker, ⌥⌘1/2/3/4 and the bridge all call this.
    func setTranscriptPaneMode(_ mode: TranscriptPaneMode) {
        guard paneCanHold(mode) else { return }
        transcriptPaneMode = mode
    }

    /// A layout only shows on the Transcript pane, so picking one from another pane goes there too; Paragraphs hands Segments its selection.
    func showTranscriptLayout(_ layout: TranscriptDisplayMode) {
        if settings.transcriptDisplayMode == .transcript, layout == .segments {
            playback.noteLayoutSelection(selectedParagraphSegmentIDs, in: selectedEntryID)
        }
        settings.transcriptDisplayMode = layout
        setTranscriptPaneMode(.transcript)
    }
}
