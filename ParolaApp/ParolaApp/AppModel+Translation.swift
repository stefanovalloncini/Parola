import Foundation
import ParolaCore

extension AppModel {
    var translationState: TranslationState {
        translationCoordinator.state(for: selectedEntryID)
    }

    var canTranslateTranscript: Bool {
        transcript != nil && !transcriptIsEmpty && selectedEntryID != nil && !translationCoordinator.isRunning
    }

    /// Why this transcript can't be translated yet: one runs at a time, and it is another's.
    var translationBusyReason: String? {
        guard translationCoordinator.isRunning, let id = translationCoordinator.activeEntryID, id != selectedEntryID,
              let entry = libraryEntry(id: id) else { return nil }
        let title = LibraryEntryDisplay.listTitle(for: entry, showsAITitle: settings.showAITitles)
        return String(localized: "“\(title)” is being translated. This one can start when it's done.")
    }

    /// How a translation request ended, so a caller reports this run and not whatever state the coordinator holds.
    enum TranslationRunResult: Equatable {
        case landed(cancelled: Bool, translation: TranscriptTranslation)
        case refused(String)
        case cancelled
        case failed(String)

        /// Whether the run landed, and if so whether it was cut short; nil when it landed nothing.
        var landedCancelled: Bool? {
            if case .landed(let cancelled, _) = self { return cancelled }
            return nil
        }
    }

    /// The one entry point for translating the open transcript: the inspector menu, the View menu
    /// and the bridge all call this.
    @discardableResult
    func translateTranscript(to language: String) async -> TranslationRunResult {
        if translationCoordinator.isRunning { return .refused("another translation is already running") }
        guard let transcript, let entryID = selectedEntryID else {
            return .refused(selectedEntryID == nil ? "the transcript is not a library entry" : "no transcript is open")
        }
        let target = language.trimmingCharacters(in: .whitespaces).lowercased()
        guard !target.isEmpty else { return .refused("the language is empty") }
        // A language already kept comes back as it was, filling only the lines an edit left untranslated.
        let kept = transcript.translation(into: target)
        if let kept, !Self.hasUntranslatedLines(transcript, in: kept) {
            await showTranslation(into: target)
            return .landed(cancelled: false, translation: kept)
        }
        let replacing = transcript.translation != nil && kept == nil
        guard let outcome = await translationCoordinator.translate(
            entryID: entryID, transcript: transcript, to: target, skipping: kept.map { Set($0.segments.keys) } ?? []
        ) else {
            if translationCoordinator.cancelRequested { return .cancelled }
            if case .failed(let message) = translationCoordinator.state { return .failed(message) }
            return .refused("the transcript has no text to translate")
        }
        // A cancelled or failed re-translation would swap a whole translation for a partial one.
        if replacing {
            if outcome.cancelled { return .cancelled }
            if outcome.failed, case .failed(let message) = translationCoordinator.state { return .failed(message) }
        }
        let filled = kept.map { liveTranslation(of: entryID, into: target) ?? $0 }
        let current = await currentTranscript(of: entryID) ?? transcript
        let translated = Self.droppingEditedLines(outcome.segments, sent: transcript, current: current)
        let translation = TranscriptTranslation(
            targetLanguage: target,
            segments: (filled?.segments ?? [:]).merging(translated) { _, new in new },
            createdAt: Date(),
            provider: outcome.provider
        )
        if let previous = transcript.translation, readAloud.reads(entryID: entryID, source: .translation(language: previous.targetLanguage)) {
            await readAloud.stop()
        }
        // The write is addressed to the entry that asked for it, so a run that finishes after the
        // user moved on still lands; only the transcript on screen is left alone.
        if selectedEntryID == entryID { self.transcript?.showTranslation(translation) }
        await persistTranslation(translation, for: entryID)
        return .landed(cancelled: outcome.cancelled, translation: translation)
    }

    /// Lines edited while the run was out came back translated from their old text, so they are left untranslated.
    static func droppingEditedLines(_ translated: [Int: String], sent: Transcript, current: Transcript) -> [Int: String] {
        let sentText = Dictionary(sent.segments.map { ($0.id, $0.text) }, uniquingKeysWith: { first, _ in first })
        let currentText = Dictionary(current.segments.map { ($0.id, $0.text) }, uniquingKeysWith: { first, _ in first })
        return translated.filter { id, _ in sentText[id] != nil && sentText[id] == currentText[id] }
    }

    private func currentTranscript(of entryID: LibraryEntry.ID) async -> Transcript? {
        if selectedEntryID == entryID { return transcript }
        return try? await library.load(entryID).document.transcript
    }

    /// What a fill lands on: the open entry's translation as it is now, so a line edited during the run stays dropped.
    private func liveTranslation(of entryID: LibraryEntry.ID, into target: String) -> TranscriptTranslation? {
        guard selectedEntryID == entryID else { return nil }
        return transcript?.translation(into: target)
    }

    /// Shows the open transcript's kept translation into `language` as it is, translating nothing.
    func showTranslation(into language: String) async {
        guard let entryID = selectedEntryID, let transcript, let kept = transcript.translation(into: language),
              transcript.translation != kept else { return }
        if let shown = transcript.translation, readAloud.reads(entryID: entryID, source: .translation(language: shown.targetLanguage)) {
            await readAloud.stop()
        }
        self.transcript?.showTranslation(kept)
        await persistTranslation(kept, for: entryID)
    }

    private static func hasUntranslatedLines(_ transcript: Transcript, in translation: TranscriptTranslation) -> Bool {
        TranslationBatcher.units(from: transcript.segments).contains { translation.segments[$0.id] == nil }
    }

    /// The one entry point for dropping a translation: the shown one goes, and the one shown before it, if kept, takes its place.
    func removeTranslation() async {
        guard let entryID = selectedEntryID, let removed = transcript?.translation else { return }
        translationCoordinator.remove(entryID: entryID)
        if readAloud.reads(entryID: entryID, source: .translation(language: removed.targetLanguage)) {
            await readAloud.stop()
        }
        transcript?.removeShownTranslation()
        registerRemovalUndo(restoring: removed, for: entryID)
        await persistTranslation(nil, for: entryID)
    }

    /// Undo shows the removed translation again and redo removes it again, each registering the other.
    private func registerRemovalUndo(restoring removed: TranscriptTranslation, for entryID: LibraryEntry.ID) {
        let actionName = String(localized: "Remove Translation")
        registerUndoStep(actionName: actionName) { model in
            guard model.selectedEntryID == entryID, model.transcript != nil else { return }
            model.transcript?.showTranslation(removed)
            model.registerUndoStep(actionName: actionName) { model in
                guard model.selectedEntryID == entryID, model.transcript?.translation == removed else { return }
                model.transcript?.removeShownTranslation()
                model.registerRemovalUndo(restoring: removed, for: entryID)
                Task { await model.persistTranslation(nil, for: entryID) }
            }
            Task { await model.persistTranslation(removed, for: entryID) }
        }
    }

    func cancelTranslation() {
        translationCoordinator.cancel()
    }

    /// Lets go of a failed run's note; a translation the entry already had stays.
    func dismissTranslationFailure() {
        guard let entryID = selectedEntryID, case .failed = translationState else { return }
        translationCoordinator.remove(entryID: entryID)
    }

    func persistTranslation(_ translation: TranscriptTranslation?, for entryID: LibraryEntry.ID) async {
        do {
            try await library.setTranslation(translation, for: entryID)
        } catch {
            ParolaLog.error(.library, "translation could not be saved to the library", [.error: .error(error)])
            warn(
                String(localized: "The translation is still on screen, but Parola couldn't save it to your library. \(FailureText.message(for: error))"),
                title: .translationNotSaved
            )
        }
    }
}
