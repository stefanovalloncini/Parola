import AppKit
import Foundation
import ParolaCore
import ParolaDictation
import UniformTypeIdentifiers

enum DictationsPage: Equatable, Sendable {
    case history, saved
}

extension AppModel {
    var dictationHistoryAllowed: Bool {
        features.isEnabled(.dictation) && !managedConfiguration.disableDictationHistory
    }

    var dictationHistoryIsOn: Bool { dictationHistoryAllowed && settings.dictationHistoryEnabled }

    /// The Dictations page is showing its History part. Over an open transcript only search results show, never the page.
    var showsDictationHistory: Bool {
        isBrowsingLibrary && LibraryListContent.showsBrowseList(hasTranscript: hasTranscript, failed: transcriptRouteFailed)
            && libraryFilter == .dictation && dictationHistoryAllowed && dictationsPage == .history
    }

    var searchMenuTitle: String? {
        showsDictationHistory ? String(localized: "Search Dictations") : route.searchTitle()
    }

    var dictationHistoryKeepsAudioNow: Bool { dictationHistoryIsOn && settings.dictationHistoryKeepsAudio }

    /// Where the history lives: next to a named library, else in Application Support. A model with neither keeps it in memory only.
    nonisolated static func dictationHistoryStore(for bootstrap: AppBootstrap) -> DictationHistoryStore? {
        let folder: URL
        if let library = bootstrap.library {
            folder = library.appendingPathComponent("Dictation History", isDirectory: true)
        } else if bootstrap.mode == .normal, !bootstrap.sideEffects.isEmpty {
            folder = AppVariant.current.applicationSupport.appending(path: "Dictation History", directoryHint: .isDirectory)
        } else {
            return nil
        }
        return DictationHistoryStore(folder: folder)
    }

    func applyDictationHistoryEnabledChange() {
        if settings.dictationHistoryEnabled {
            dictationsPage = .history
        } else {
            dictationHistory.clear()
            dictationsPage = .saved
        }
    }

    func applyDictationHistoryRetentionChange() {
        dictationHistory.retention = settings.dictationHistoryRetention
        sweepDictationHistory()
    }

    func applyDictationHistoryAudioChange() {
        if !settings.dictationHistoryKeepsAudio { dictationHistory.removeAllAudio() }
        stopDictationAudioIfGone()
    }

    /// Run once after settings are read in bulk, at launch and after an import or a reset. The deleting and sweeping belong to launches that own the history.
    func applyDictationHistoryAfterReload(launching: Bool = false) {
        dictationHistory.retention = settings.dictationHistoryRetention
        if launching, dictationHistoryIsOn { dictationHistory.load() }
        guard activeSideEffects.contains(.dictationHistorySweep) else { return }
        guard dictationHistoryIsOn else {
            dictationHistory.clear()
            dictationsPage = .saved
            return
        }
        if !settings.dictationHistoryKeepsAudio { dictationHistory.removeAllAudio() }
        sweepDictationHistory()
    }

    private func sweepDictationHistory() {
        dictationHistory.sweep(now: ClockTrust.date(in: defaults))
    }

    func startDictationHistoryDayWatcher() {
        dictationHistoryDayTask?.cancel()
        dictationHistoryDayTask = Task { [weak self] in
            for await _ in NotificationCenter.default.notifications(named: .NSCalendarDayChanged) {
                self?.sweepDictationHistory()
            }
        }
    }

    @discardableResult
    func recordDictationTake(_ report: DictationTakeReport) -> UUID? {
        guard dictationHistoryIsOn else {
            if let audio = report.details.audioURL { DictationHistoryStore.deleteScratch(audio) }
            return nil
        }
        return dictationHistory.took(report)
    }

    // MARK: - Actions

    private var dictationPasteboard: NSPasteboard {
        mode == .test ? NSPasteboard(name: NSPasteboard.Name("app.parola.test.dictationHistory")) : .general
    }

    @discardableResult
    func copyDictations(_ ids: [UUID], original: Bool = false) -> String? {
        let texts = ids.compactMap { dictationHistory.record(id: $0) }
            .map { original ? $0.originalText ?? $0.finalText : $0.finalText }
            .filter { !$0.isEmpty }
        guard !texts.isEmpty else { return nil }
        let text = texts.joined(separator: "\n\n")
        copyDictationText(text)
        return text
    }

    func copyDictationText(_ text: String) {
        let pasteboard = dictationPasteboard
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        announce(String(localized: "Copied"), priority: .low)
    }

    func deleteDictations(_ ids: Set<UUID>) {
        let gone = dictationHistory.delete(ids)
        guard !gone.isEmpty else { return }
        stopDictationAudioIfGone()
        registerDeleteUndo(gone)
    }

    private func registerDeleteUndo(_ gone: [DictationRecord]) {
        let name = gone.count == 1 ? String(localized: "Delete Dictation") : String(localized: "Delete Dictations")
        registerUndoStep(actionName: name) { model in
            model.dictationHistory.restore(gone)
            model.registerRestoreUndo(gone)
        }
    }

    private func registerRestoreUndo(_ restored: [DictationRecord]) {
        let name = restored.count == 1 ? String(localized: "Delete Dictation") : String(localized: "Delete Dictations")
        registerUndoStep(actionName: name) { model in
            model.dictationHistory.delete(Set(restored.map(\.id)))
            model.registerDeleteUndo(restored)
        }
    }

    func clearDictationHistory() {
        dictationHistory.clear()
        stopDictationAudioIfGone()
    }

    // MARK: - Audio

    /// Plays the row's audio, or stops it when it is the one playing. Nothing starts while a take, a dictation or captions use the microphone.
    func toggleDictationAudio(_ id: UUID) async {
        if dictationAudio.playingID == id {
            dictationAudio.stop()
            return
        }
        guard readingBlockedReason == nil, let record = dictationHistory.record(id: id), dictationHistory.hasAudio(record),
              let url = await dictationHistory.audioURL(for: record),
              readingBlockedReason == nil, dictationHistory.record(id: id) != nil else { return }
        for player in ownPlayers() where player.isPlaying() { player.pause() }
        readAloud.mediaStartedPlaying()
        if !dictationAudio.play(id, url: url) {
            warn(String(localized: "Couldn't play the dictation's audio."), title: .dictationAudioNotPlayed)
        }
    }

    func stopDictationAudio() {
        dictationAudio.stop()
    }

    /// Playing stops once its row is gone: deleted, swept, without its audio, or left out of `shown`.
    func stopDictationAudioIfGone(shown: Set<UUID>? = nil) {
        guard let id = dictationAudio.playingID else { return }
        if shown?.contains(id) != false, let record = dictationHistory.record(id: id), dictationHistory.hasAudio(record) { return }
        dictationAudio.stop()
    }

    func exportDictationAudio(_ id: UUID) async {
        guard let record = dictationHistory.record(id: id), dictationHistory.hasAudio(record),
              let source = await dictationHistory.audioURL(for: record) else { return }
        let types = UTType(filenameExtension: source.pathExtension).map { [$0] } ?? []
        guard let destination = await filePicker.chooseSaveDestination(
            suggestedName: Self.dictationAudioName(for: record, fileExtension: source.pathExtension), allowedTypes: types
        ) else { return }
        await tellSaving(destination, orLog: "dictation audio export failed") {
            try await OffMain.io {
                let fileManager = FileManager.default
                guard source.resolvingSymlinksInPath().path != destination.resolvingSymlinksInPath().path else { return }
                if fileManager.fileExists(atPath: destination.path) { try fileManager.removeItem(at: destination) }
                try fileManager.copyItem(at: source, to: destination)
                OutputMarker.mark(destination)
            }
        }
    }

    /// The date and time the take ended, then its first words: `2026-12-01 14.05 Send the report to Marco.m4a`.
    nonisolated static func dictationAudioName(
        for record: DictationRecord, fileExtension: String = "m4a", timeZone: TimeZone = .current, bundle: Bundle = .main
    ) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: record.date)
        func two(_ value: Int?) -> String { String(format: "%02ld", value ?? 0) }
        let stamp = "\(parts.year ?? 0)-\(two(parts.month))-\(two(parts.day)) \(two(parts.hour)).\(two(parts.minute))"
        let text = record.finalText.isEmpty ? record.rawText : record.finalText
        let words = text.split(whereSeparator: \.isWhitespace).prefix(6).joined(separator: " ")
        let head = String(String(words.map { "/:".contains($0) ? "-" : $0 }).prefix(60))
            .trimmingCharacters(in: CharacterSet.punctuationCharacters.union(.whitespaces))
        let base = "\(stamp) \(head.isEmpty ? String(localized: "Dictation", bundle: bundle) : head)"
        return fileExtension.isEmpty ? base : "\(base).\(fileExtension)"
    }

    func openDictationHistory(selecting id: UUID? = nil) {
        guard dictationHistoryAllowed, settings.dictationHistoryEnabled else { return }
        dictationsPage = .history
        dictationHistorySelection = id.map { [$0] } ?? []
        browseCategory(.dictation)
    }

    /// The app the text can go back into: running, known, and not Parola itself.
    func insertAgainTarget(for record: DictationRecord) -> NSRunningApplication? {
        guard let bundleID = record.bundleID, bundleID != Bundle.main.bundleIdentifier else { return nil }
        return NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first { !$0.isTerminated }
    }

    func canInsertAgain(_ record: DictationRecord) -> Bool {
        record.hasText && (mode == .test ? record.bundleID != nil : insertAgainTarget(for: record) != nil)
    }

    @discardableResult
    func insertDictationAgain(_ id: UUID) async -> Bool {
        guard let record = dictationHistory.record(id: id), record.hasText else { return false }
        if mode == .test {
            guard record.bundleID != nil else { return false }
            await CapturingTextInserter().insert(record.finalText)
            dictationHistory.change(id) { $0.outcome = .inserted }
            return true
        }
        guard let app = insertAgainTarget(for: record) else { return false }
        _ = await AppActivationWaiter().bringForward(app, timeout: .milliseconds(1_500))
        try? await Task.sleep(for: .milliseconds(max(150, settings.dictationPasteDelayMs)))
        do {
            try await insertDictationText(record.finalText, into: app, url: record.host.flatMap { URL(string: "https://\($0)") })
            dictationHistory.change(id) { $0.outcome = .inserted }
            return true
        } catch {
            warn(String(localized: "Couldn't insert it. The text is on the clipboard."), title: .dictationNotInserted)
            return false
        }
    }

    private func insertDictationText(_ text: String, into app: NSRunningApplication, url: URL?) async throws {
        let workflow = DictationWorkflowMap.resolve(in: dictationWorkflows(), bundleID: app.bundleIdentifier, url: url)
        let base: any TextInserter = (workflow.insertion ?? Self.defaultDictationInsertion(forBundleID: app.bundleIdentifier)) == .keystroke
            ? KeystrokeTextInserter()
            : ClipboardPasteInserter(restoreDelay: ClipboardPasteInserter.restoreDelay(forBundleID: app.bundleIdentifier))
        let target = DictationTarget(processID: app.processIdentifier, bundleID: app.bundleIdentifier, appName: app.localizedName, url: url)
        try await TargetedTextInserter(base: base, target: target).insert(text)
    }

    /// The menu's ⌥ item: the text goes to whatever app is in front, at its cursor.
    func insertDictationIntoFrontmostApp(_ id: UUID) async {
        guard let record = dictationHistory.record(id: id), record.hasText else { return }
        if mode == .test {
            await CapturingTextInserter().insert(record.finalText)
            return
        }
        guard let app = NSWorkspace.shared.frontmostApplication, app.bundleIdentifier != Bundle.main.bundleIdentifier else { return }
        do {
            try await insertDictationText(record.finalText, into: app, url: nil)
        } catch {
            warn(String(localized: "Couldn't insert it. The text is on the clipboard."), title: .dictationNotInserted)
        }
    }

    @discardableResult
    func saveDictationToLibrary(_ id: UUID) async -> String? {
        guard let record = dictationHistory.record(id: id), record.libraryEntryID == nil, record.hasText else {
            return dictationHistory.record(id: id)?.libraryEntryID
        }
        let audio = dictationHistory.hasAudio(record) ? await dictationHistory.audioURL(for: record) : nil
        let transcript = Transcript(
            segments: [TranscriptSegment(id: 0, start: 0, end: record.duration, text: record.finalText)],
            language: record.translatedInto ?? record.language ?? "auto", modelName: record.model ?? "", durationSeconds: record.duration
        )
        do {
            let entry = try await library.add(
                transcript: transcript, audioSource: audio, category: .dictation, title: record.headline, source: .microphone,
                consumesAudio: false, sourceAppBundleID: record.bundleID
            )
            dictationHistory.change(id) { $0.libraryEntryID = entry.id }
            refreshLibrary()
            announce(String(localized: "Saved to Dictations"), priority: .medium)
            return entry.id
        } catch {
            ParolaLog.error(.library, "a dictation could not be saved to the library", [.error: .error(error)])
            warn(String(localized: "Couldn't save the dictation to the library."), title: .libraryNotSaved)
            return nil
        }
    }

    func showDictationInLibrary(_ record: DictationRecord) {
        guard let entryID = record.libraryEntryID else { return }
        openEntryFromLibrary(entryID, inNewWindow: false)
    }

    /// On the dictation model unless `model` names another. `failure` hears why it failed in place of the main window's warning.
    @discardableResult
    func transcribeDictationAgain(_ id: UUID, model: String? = nil, failure: ((String) -> Void)? = nil) async -> Bool {
        await dictationHistory.settle()
        guard let record = dictationHistory.record(id: id), dictationHistory.hasAudio(record),
              let audio = await dictationHistory.audioURL(for: record), !dictationHistory.transcribing.contains(id)
        else { return false }
        dictationHistory.setNotice(id, nil)
        if let model, !modelResidency.isInstalled(model) {
            let message = String(localized: "\(Self.modelLabel(model)) isn't installed on this Mac.")
            if let failure { failure(message) } else { warn(message, title: .dictationNotTranscribed) }
            return false
        }
        dictationHistory.setTranscribing(id, true)
        defer { dictationHistory.setTranscribing(id, false) }
        let language = record.language ?? dictationBaseLanguage()
        let model = model ?? ModelCatalog.dictationModel(picked: dictationPickedModel, language: language).model
        let options = TranscriptionOptions(
            model: model, language: language, task: .transcribe, initialPrompt: dictationInitialPrompt(language: language, model: model)
        )
        let before = record
        do {
            let transcript = try await dictationController.fallbackSession.transcribe(
                source: FileAudioSource(url: audio), options: options, downloadProgress: nil
            )
            modelResidency.retryPendingUnloads()
            let raw = transcript.text.trimmingCharacters(in: .whitespacesAndNewlines)
            let processed = await historyProcessor(for: record).processReporting(raw)
            guard dictationHistory.record(id: id)?.hasSameText(as: record) == true else { return false }
            dictationHistory.change(id) {
                $0.rawText = raw
                $0.finalText = processed.textToInsert
                $0.cleanupFailure = processed.cleanupFailure
                $0.styleID = processed.styleID
                $0.model = transcript.modelName.isEmpty ? model : transcript.modelName
                $0.interrupted = nil
            }
            registerTranscribeAgainUndo(before)
            return true
        } catch {
            modelResidency.retryPendingUnloads()
            ParolaLog.error(.dictation, "a dictation could not be transcribed again", [.error: .error(error)])
            let message = String(localized: "Couldn't transcribe it again. \(FailureText.presented(error).localizedDescription)")
            if let failure { failure(message) } else { warn(message, title: .dictationNotTranscribed) }
            return false
        }
    }

    /// A take run again from its failure card: its text goes into its app when that app is in front, else onto the clipboard. Nil when it heard nothing.
    func insertRetriedDictation(_ id: UUID) async -> DictationOutcome? {
        guard let record = dictationHistory.record(id: id), record.hasText else { return nil }
        let outcome: DictationOutcome
        if mode == .test {
            await CapturingTextInserter().insert(record.finalText)
            outcome = .inserted
        } else if let app = insertAgainTarget(for: record) {
            do {
                try await insertDictationText(record.finalText, into: app, url: record.host.flatMap { URL(string: "https://\($0)") })
                outcome = .inserted
            } catch {
                outcome = .onClipboard(reason: error.localizedDescription)
            }
        } else {
            copyDictationText(record.finalText)
            outcome = .onClipboard(reason: TextInsertionError.targetChanged.localizedDescription)
        }
        dictationHistory.change(id) { $0.outcome = outcome }
        return outcome
    }

    private func registerTranscribeAgainUndo(_ previous: DictationRecord) {
        registerUndoStep(actionName: String(localized: "Transcribe Again")) { model in
            guard let current = model.dictationHistory.record(id: previous.id) else { return }
            model.dictationHistory.change(previous.id) {
                $0.rawText = previous.rawText
                $0.finalText = previous.finalText
                $0.cleanupFailure = previous.cleanupFailure
                $0.styleID = previous.styleID
                $0.model = previous.model
                $0.interrupted = previous.interrupted
            }
            model.registerTranscribeAgainUndo(current)
        }
    }

    /// The take's own app, site and language to translate into, with no context read now: the frontmost app has moved on since.
    private func historyProcessor(for record: DictationRecord) -> any TextPostProcessor {
        let url = record.host.flatMap { URL(string: "https://\($0)") }
        let target = DictationTarget(processID: 0, bundleID: record.bundleID, appName: record.appName, url: url)
        var pieces = dictationProcessorPieces(
            withContext: false,
            translation: record.translatesInto.map { dictationController.translation.translation(into: $0, spokenIn: record.language) }
        )
        let sends = DictationWorkflowMap.resolve(in: dictationWorkflows(), bundleID: record.bundleID, url: url).sends
        if DictationSend(endWordSends: settings.dictationEndWordSends).overridden(by: sends).endWordSends {
            pieces.prompt.translation?.withoutOrders = { SpokenSendWord().taking(from: $0) }
        }
        return Self.dictationProcessor(for: target, pieces: pieces)
    }

    /// Runs the clean-up again on the text as spoken and updates the row: never copied, never inserted. A row changed or deleted meanwhile is left alone.
    @discardableResult
    func cleanUpDictationAgain(_ id: UUID) async -> Bool {
        guard let record = dictationHistory.record(id: id), record.cleanupFailure != nil, !record.rawText.isEmpty,
              !dictationHistory.transcribing.contains(id) else { return false }
        dictationHistory.setNotice(id, nil)
        dictationHistory.setTranscribing(id, true)
        defer { dictationHistory.setTranscribing(id, false) }
        let processed = await historyProcessor(for: record).processReporting(record.rawText)
        guard dictationHistory.record(id: id)?.hasSameText(as: record) == true else { return false }
        if let failure = processed.cleanupFailure {
            dictationHistory.change(id) { $0.cleanupFailure = failure }
            announce(failure.note(), priority: .medium)
            return false
        }
        let cleaned = processed.textToInsert
        guard processed.cleanedUp || record.translatesInto != nil, !cleaned.isEmpty else {
            let notice = String(localized: "No cleanup style for this app now")
            dictationHistory.setNotice(id, notice)
            announce(notice, priority: .medium)
            return false
        }
        dictationHistory.change(id) {
            $0.finalText = cleaned
            $0.cleanupFailure = nil
            $0.styleID = processed.styleID
        }
        registerCleanUpAgainUndo(record)
        return true
    }

    private func registerCleanUpAgainUndo(_ previous: DictationRecord) {
        registerUndoStep(actionName: String(localized: "Clean Up Again")) { model in
            guard let current = model.dictationHistory.record(id: previous.id) else { return }
            model.dictationHistory.change(previous.id) {
                $0.finalText = previous.finalText
                $0.cleanupFailure = previous.cleanupFailure
                $0.styleID = previous.styleID
            }
            model.registerCleanUpAgainUndo(current)
        }
    }
}

private extension DictationRecord {
    /// An action that waited writes back only over the text it started from.
    func hasSameText(as other: DictationRecord) -> Bool {
        rawText == other.rawText && finalText == other.finalText
    }
}
