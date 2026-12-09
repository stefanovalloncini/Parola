import Foundation
import ParolaCore

/// An entry whose audio goes once its day is over, unless something keeps it first.
struct PendingAudioRemoval: Codable, Equatable, Sendable {
    let entryID: LibraryEntry.ID
    let dueAt: Date
    /// The audio as it was when the transcript landed: a mic track folded in or a replaced file changes it, and then it stays.
    let audioFilename: String
    let audioBytes: Int64
}

enum AudioRemovalVerdict: Equatable, Sendable {
    case remove
    case wait
    case keep
}

extension AppModel {

    /// How long a new transcript keeps its audio, so one that came out wrong can still be transcribed again.
    nonisolated static let audioRemovalGrace: TimeInterval = 24 * 60 * 60
    /// How soon a due removal looks again at an entry that is playing or still in use.
    nonisolated static let audioRemovalRetry: TimeInterval = 10 * 60

    var audioRemovalsFileURL: URL {
        library.libraryURL.appendingPathComponent("audio-removals.json")
    }

    // MARK: - The setting

    /// The switch's setter: off at once, which keeps every audio still waiting; on only once its question is answered.
    func setRemovesTranscribedAudio(_ on: Bool) {
        if on {
            if !removesTranscribedAudio { askingToRemoveTranscribedAudio = true }
        } else {
            askingToRemoveTranscribedAudio = false
            removesTranscribedAudio = false
            cancelAudioRemovals()
        }
    }

    func confirmRemovingTranscribedAudio() {
        askingToRemoveTranscribedAudio = false
        removesTranscribedAudio = true
    }

    func cancelAudioRemovals() {
        audioRemovalTimer?.cancel()
        audioRemovalTimer = nil
        guard !pendingAudioRemovals.isEmpty else { return }
        pendingAudioRemovals = [:]
        savePendingAudioRemovals()
    }

    nonisolated static func audioKeptForExportsNote(title: String, bundle: Bundle = .main) -> String {
        String(localized: "Parola kept the audio of “\(title)” because Auto-Export didn't write all its files.", bundle: bundle)
    }

    func audioRemovalDue(of id: LibraryEntry.ID) -> Date? {
        removesTranscribedAudio ? pendingAudioRemovals[id]?.dueAt : nil
    }

    // MARK: - After a landing

    nonisolated static func wroteEverything(_ batch: ExportBatch) -> Bool {
        batch.problem == nil && batch.results.allSatisfy { $0.error == nil }
    }

    nonisolated static func hasWords(_ transcript: Transcript) -> Bool {
        transcript.segments.contains { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    /// Rules that would write a landing's transcript into an Auto-Export folder that isn't chosen: `exportTranscript` skips them and returns nothing.
    func autoExportRulesNeedMissingFolder(_ landing: RunLanding) -> Bool {
        guard autoExportFolder == nil, sidecarRoute(audioSource: landing.audioSource, source: landing.source) == .autoExportFolder else {
            return false
        }
        let planned = AutoExportEngine.plannedPresets(
            rules: autoExportRules, sourceExtension: landing.audioSource?.pathExtension ?? "vtt", presets: exportPresets
        )
        return !planned.isEmpty
    }

    /// The whole rule: a new entry this launch's landing added, from a run's whole transcript of its own audio, whose stored
    /// transcript has words and whose landing steps all wrote, with nothing else on the entry, loses its audio a day later.
    /// Everything else keeps it.
    func settleAudio(of entry: LibraryEntry, after landing: RunLanding, exportsWrote: Bool) async {
        guard landing.mayRemoveAudio, removesTranscribedAudio, entriesLandedThisLaunch.contains(entry.id) else { return }
        guard exportsWrote else {
            keepAudio(of: entry.id)
            nonFatalWarning = Self.audioKeptForExportsNote(title: LibraryEntryDisplay.title(for: entry))
            return
        }
        // Another landing of this entry is still at its steps: it decides when it ends.
        guard entriesFinishingLanding[entry.id] == nil else { return }
        guard let loaded = try? await library.load(entry.id), let name = loaded.entry.manifest.audioFilename,
              !name.isEmpty else { return }
        let bytes = await Self.fileBytes(loaded.entry.bundleURL.appendingPathComponent(name))
        guard removesTranscribedAudio, !entriesKeepingAudio.contains(entry.id), entriesFinishingLanding[entry.id] == nil,
              loaded.entry.deletedAt == nil, loaded.entry.audioDeletedAt == nil, bytes > 0 else { return }
        guard Self.hasWords(loaded.document.transcript), micTrackRecords[entry.id] == nil, micTracksArriving[entry.id] == nil else {
            keepAudio(of: entry.id)
            return
        }
        pendingAudioRemovals[entry.id] = PendingAudioRemoval(
            entryID: entry.id, dueAt: audioRemovalNow().addingTimeInterval(Self.audioRemovalGrace),
            audioFilename: name, audioBytes: bytes
        )
        guard savePendingAudioRemovals() else {
            pendingAudioRemovals[entry.id] = nil
            return
        }
        armAudioRemovalTimer()
    }

    /// Keep Audio, and everything after which an entry's audio stays: its removal goes, and nothing this launch schedules another.
    func keepAudio(of id: LibraryEntry.ID) {
        entriesKeepingAudio.insert(id)
        forgetAudioRemoval(of: id)
    }

    func forgetAudioRemoval(of id: LibraryEntry.ID) {
        guard pendingAudioRemovals.removeValue(forKey: id) != nil else { return }
        savePendingAudioRemovals()
    }

    // MARK: - Across a quit

    /// With the switch off, what an earlier launch left waiting is dropped and its audio stays.
    func loadPendingAudioRemovals() {
        guard let data = try? Data(contentsOf: audioRemovalsFileURL) else { return }
        guard removesTranscribedAudio else {
            try? FileManager.default.removeItem(at: audioRemovalsFileURL)
            return
        }
        let rows = (try? JSONDecoder().decode([PendingAudioRemoval].self, from: data)) ?? []
        pendingAudioRemovals = Dictionary(rows.map { ($0.entryID, $0) }, uniquingKeysWith: { _, later in later })
    }

    @discardableResult
    func savePendingAudioRemovals() -> Bool {
        let rows = pendingAudioRemovals.values.sorted { $0.dueAt < $1.dueAt }
        do {
            try JSONEncoder().encode(rows).write(to: audioRemovalsFileURL, options: .atomic)
            return true
        } catch {
            ParolaLog.error(.library, "the audio waiting to be deleted could not be listed", [.error: .error(error)])
            return false
        }
    }

    // MARK: - When the day is over

    /// At launch, once the mic tracks that waited for their entries are in and the launch's library list has landed.
    func startAudioRemovalSweeps() {
        sweepsAudioRemovalsOnItsOwn = true
        guard !pendingAudioRemovals.isEmpty else { return }
        Task { [weak self] in
            await self?.micTrackFolds?.value
            await self?.libraryRefreshTask?.value
            await self?.sweepAudioRemovals()
        }
    }

    func armAudioRemovalTimer(retryingSoon: Bool = false) {
        audioRemovalTimer?.cancel()
        audioRemovalTimer = nil
        guard sweepsAudioRemovalsOnItsOwn, let next = pendingAudioRemovals.values.map(\.dueAt).min() else { return }
        let untilDue = next.timeIntervalSince(audioRemovalNow())
        let wait = retryingSoon ? Self.audioRemovalRetry : min(max(untilDue, 1), 60 * 60)
        let clock = clock
        audioRemovalTimer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(wait), clock: clock)
            guard !Task.isCancelled else { return }
            // Its own task: the next arming cancels this one, and a cancel must not reach a removal halfway.
            Task { [weak self] in await self?.sweepAudioRemovals() }
        }
    }

    /// Deletes the audio whose day is over; one in use or playing waits, and one that changed or lost its words keeps its audio.
    func sweepAudioRemovals() async {
        guard !isSweepingAudioRemovals else { return }
        guard removesTranscribedAudio else {
            cancelAudioRemovals()
            return
        }
        isSweepingAudioRemovals = true
        var waiting = false
        let now = audioRemovalNow()
        for row in pendingAudioRemovals.values.sorted(by: { $0.dueAt < $1.dueAt }) where row.dueAt <= now {
            switch await removeDueAudio(row) {
            case .remove, .keep: forgetAudioRemoval(of: row.entryID)
            case .wait: waiting = true
            }
        }
        isSweepingAudioRemovals = false
        armAudioRemovalTimer(retryingSoon: waiting)
    }

    private func removeDueAudio(_ row: PendingAudioRemoval) async -> AudioRemovalVerdict {
        let loaded: LoadedEntry
        do {
            loaded = try await library.load(row.entryID)
        } catch LibraryStore.LibraryError.notFound {
            return .keep
        } catch {
            return .wait
        }
        guard let name = loaded.entry.manifest.audioFilename else { return .keep }
        let bytes = await Self.fileBytes(loaded.entry.bundleURL.appendingPathComponent(name))
        let hasWords = Self.hasWords(loaded.document.transcript)
        let verdict = {
            self.audioRemovalVerdict(on: row, entry: loaded.entry, audioFilename: name, audioBytes: bytes, hasWords: hasWords)
        }
        guard verdict() == .remove else { return verdict() }
        if selectedEntryID == row.entryID, !(await flushPendingTranscriptSave()) { return .wait }
        // No suspension from here to the store's delete: nothing can start on the entry in between.
        guard verdict() == .remove else { return verdict() }
        if await removeAudio(of: row.entryID) != nil {
            ParolaLog.info(.library, "a transcript kept its audio past its day")
            return entryAudioIsBusy(row.entryID) ? .wait : .keep
        }
        return .remove
    }

    func audioRemovalVerdict(
        on row: PendingAudioRemoval, entry: LibraryEntry, audioFilename: String, audioBytes: Int64, hasWords: Bool
    ) -> AudioRemovalVerdict {
        guard removesTranscribedAudio, pendingAudioRemovals[row.entryID] == row, !entriesKeepingAudio.contains(row.entryID) else {
            return .keep
        }
        guard entry.deletedAt == nil, entry.audioDeletedAt == nil, audioFilename == row.audioFilename,
              audioBytes == row.audioBytes, hasWords else { return .keep }
        if micTrackRecords[row.entryID] != nil || micTracksArriving[row.entryID] != nil { return .keep }
        if libraryEntry(id: row.entryID) == nil || entryAudioIsBusy(row.entryID) || entryAudioIsPlaying(row.entryID) { return .wait }
        return .remove
    }
}
