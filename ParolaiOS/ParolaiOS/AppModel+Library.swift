import Foundation
import SwiftUI
import ParolaCore

extension AppModel {
    /// RootView owns the selection and may not exist yet, so an open waits in `pendingOpenEntryID` until it is up.
    func registerIntentPerformers() {
        IntentPerformers.library.withLock { $0 = library }
        IntentPerformers.entryTitle.withLock { $0 = { LibraryEntryDisplay.listTitle(for: $0, showsAITitle: .unlessNamed) } }
        IntentPerformers.openLatest = { [library, weak self] in
            let latest = try await IntentTranscriptLookup.latestTranscriptText(in: library, rescan: false, skipping: .dictation)
            self?.pendingOpenEntryID = latest.entryID
            return latest.text
        }
        LiveCaptionsPerformer.set = { [weak self] on in
            guard let self else { return }
            if on, coordinator.hasTake {
                await widgets.setLiveCaptions(false)
                throw RecordingIntentError.captionsDuringTake
            }
            if on, dictation.blocksCaptions {
                await widgets.setLiveCaptions(false)
                throw RecordingIntentError.captionsDuringDictation
            }
            await widgets.setLiveCaptions(on)
        }
        IntentPerformers.openEntry = { [weak self] id in
            self?.pendingOpenEntryID = id
        }
        registerRecordingPerformers()
    }

    func endLiveCaptions() async {
        guard widgets.liveCaptionsOpen else { return }
        await liveCaptionsTeardown?()
        widgets.liveCaptionsOpen = false
        Task { await widgets.setLiveCaptions(false) }
    }

    private func registerRecordingPerformers() {
        let start: @MainActor () async throws -> Void = { [weak self] in
            guard let self else { return }
            try await refuseUnseenDownloadQuestion()
            // iOS refuses the microphone to an intent that has returned, so the wait happens here.
            guard await coordinator.finishingTakeEnded(within: .seconds(20)) else { throw RecordingIntentError.stillSaving }
            coordinator.startRecording()
            NotificationCenter.default.post(name: .parolaStartRecording, object: nil)
        }
        let stop: @MainActor () async -> String = { [weak self] in
            guard let self else { return "" }
            guard coordinator.hasTake else {
                recordingActivity.endStale()
                return ""
            }
            return await coordinator.stopAndWaitForText()
        }
        IntentPerformers.startRecording = start
        IntentPerformers.stopRecording = stop
        RecordingPerformers.startTake = start
        RecordingPerformers.stopTake = { _ = await stop() }
        RecordingPerformers.pauseTake = { [weak self] in self?.coordinator.setPaused(true) }
        RecordingPerformers.resumeTake = { [weak self] in
            guard let coordinator = self?.coordinator else { return }
            guard coordinator.hasTake else {
                coordinator.postTakeNotice?(String(localized: "The recording ended while it was paused. What was recorded is in your library."))
                return
            }
            await coordinator.setPaused(false)?.value
        }
        RecordingPerformers.markMoment = { [weak self] in self?.coordinator.markMoment() }
        if !LibraryStore.isTestProcess {
            coordinator.activityChanged = { [recordingActivity] in recordingActivity.handle($0) }
        }
    }

    func endStaleRecordingActivities() {
        guard !LibraryStore.isTestProcess, !coordinator.hasTake else { return }
        recordingActivity.endStale()
    }

    func refreshLibrary() {
        refreshTask?.cancel()
        refreshTask = Task { [weak self] in
            guard let self else { return }
            let active = await library.list()
            let deleted = await library.listDeleted()
            guard !Task.isCancelled else { return }
            self.libraryEntries = active
            self.deletedEntries = deleted
            self.labels.libraryChanged(active: active, deleted: deleted)
            self.libraryRevision &+= 1
            self.widgets.libraryLoaded()
        }
    }

    /// Picks up what another process saved into the library while the app was in the background.
    func refreshLibraryIfChangedElsewhere() {
        Task { [weak self, library] in
            guard await library.folderChangedElsewhere() else { return }
            await library.dropCaches()
            self?.refreshLibrary()
        }
    }

    /// An edit to an entry's notes or labels is in the library, or could not be saved.
    func entryEditEnded(_ failure: (any Error)?) {
        if let failure { lastError = FailureText.message(for: failure) }
        refreshLibrary()
    }

    static let searchSnippetLimit = 25

    func setPinned(_ pinned: Bool, for id: LibraryEntry.ID) {
        Task {
            do {
                try await library.setPinned(pinned, for: id)
            } catch {
                lastError = FailureText.message(for: error)
            }
            refreshLibrary()
        }
    }

    func markOpened(_ id: LibraryEntry.ID) {
        Task {
            guard (try? await library.markOpened(id: id)) != nil else { return }
            refreshLibrary()
        }
    }

    func setCategory(_ category: EntryCategory, for id: LibraryEntry.ID) {
        Task {
            do {
                try await library.setCategory(category, for: id)
            } catch {
                lastError = FailureText.message(for: error)
            }
            refreshLibrary()
        }
    }

    func renameEntry(_ id: LibraryEntry.ID, to name: String) async {
        do {
            try await library.renameEntry(id, to: name)
        } catch {
            lastError = FailureText.message(for: error)
        }
        refreshLibrary()
    }

    enum ShareItem: Equatable {
        case text(String)
        case audio(URL)
    }

    /// The transcript as text, or the entry's audio while nothing has been transcribed.
    func shareItem(for id: LibraryEntry.ID) async -> ShareItem? {
        guard let loaded = try? await library.load(id) else { return nil }
        let transcript = loaded.document.transcript
        let text = await Task.detached(priority: .userInitiated) { TranscriptParagraphRule.plainText(of: transcript) }.value
        if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return .text(text) }
        return loaded.document.audioURL.map(ShareItem.audio)
    }

    static func offersShare(_ entry: LibraryEntry) -> Bool {
        entry.manifest.audioFilename != nil || entry.wordCount != 0
    }

    func restoreAllDeleted() {
        let ids = deletedEntries.map(\.id)
        let earlier = restoringAll
        restoringAll = Task {
            await earlier?.value
            for id in ids {
                do { try await library.restore(id) } catch { lastError = FailureText.message(for: error) }
            }
            refreshLibrary()
        }
    }

    /// Deletes for good, leaving out any entry recovered since the list was drawn.
    @discardableResult
    func purgeDeleted(_ ids: [LibraryEntry.ID]) -> Task<Void, Never> {
        let earlier = restoringAll
        return Task {
            await earlier?.value
            for id in ids {
                do {
                    try await library.purge(id, onlyIfDeleted: true)
                    chatDrafts[id] = ""
                } catch LibraryStore.LibraryError.notInTrash(_) {
                    continue
                } catch {
                    lastError = FailureText.message(for: error)
                }
            }
            refreshLibrary()
        }
    }

    func deleteEntry(_ id: LibraryEntry.ID) {
        Task {
            do {
                try await library.delete(id)
            } catch {
                lastError = FailureText.message(for: error)
            }
            refreshLibrary()
        }
    }

    func restoreEntry(_ id: LibraryEntry.ID) {
        Task {
            do {
                try await library.restore(id)
            } catch {
                lastError = FailureText.message(for: error)
            }
            refreshLibrary()
        }
    }

    func search(_ query: String) {
        searchTask?.cancel()
        let q = query.trimmingCharacters(in: .whitespaces)
        currentQuery = q
        if q.isEmpty {
            searchScores = nil
            searchSnippets = [:]
            return
        }
        searchTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled, let self else { return }
            let matches = await library.search(q, snippetLimit: Self.searchSnippetLimit)
            guard !Task.isCancelled else { return }
            searchScores = Dictionary(uniqueKeysWithValues: matches.map { ($0.entryID, $0.score) })
            searchSnippets = Dictionary(
                matches.filter { !$0.snippet.isEmpty }.map { ($0.entryID, $0.snippet) },
                uniquingKeysWith: { first, _ in first }
            )
            let listed = Set(libraryEntries.map(\.id))
            // A hit the list hasn't caught up with yet shows once the refresh lands.
            if matches.contains(where: { !listed.contains($0.entryID) }) { refreshLibrary() }
        }
    }
}

extension AppModel {
    /// Points takes at a folder beside the library, then brings back the ones a kill left there. Runs once at launch, before any take.
    func recoverInflightTakes() {
        let folder = library.libraryURL.appendingPathComponent("inflight", isDirectory: true)
        InflightRecovery.prepareFolder(folder)
        InflightRecovery.rescueLegacyTakes(from: URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true), into: folder)
        RecordingScratch.setDirectory(folder)
        Task(priority: .utility) { [library, coordinator, weak self] in
            let outcome = await InflightRecovery.sweep(
                folder: folder, library: library,
                isInUse: { await coordinator.isWritingTake($0) },
                finish: { await coordinator.postProcessed($0) }
            )
            if outcome.deleted > 0 {
                ParolaLog.notice(.appRecovery, "stale in-flight takes deleted", [.count: .int(outcome.deleted)])
            }
            guard outcome.recovered > 0 else { return }
            ParolaLog.notice(.appRecovery, "orphaned takes brought back", [.count: .int(outcome.recovered)])
            self?.refreshLibrary()
        }
    }
}
