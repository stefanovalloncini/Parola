import Foundation
import ParolaCore

/// An entry whose audio goes once its day is over, unless something keeps it first.
struct PendingAudioRemoval: Codable, Equatable, Sendable {
    let entryID: LibraryEntry.ID
    let dueAt: Date
    /// The audio as it was when the transcript landed: a mic track folded in or a replaced file changes it, and then it stays.
    let audioFilename: String
    let audioBytes: Int64
    /// The file's number on its disk: a copy brought back from a backup gets a new one, so restored audio stays.
    let audioFileNumber: UInt64
}

struct AudioFileStamp: Equatable, Sendable {
    let bytes: Int64
    let fileNumber: UInt64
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
    /// Set when the list on disk may still name an audio something here kept: the next launch drops the list instead of reading it.
    nonisolated static let audioRemovalsUnsureKey = "audioRemovalsListUnsure"

    var audioRemovalsFileURL: URL {
        library.libraryURL.appendingPathComponent("audio-removals.json")
    }

    // MARK: - The setting

    /// The switch's setter: off at once, which keeps every audio still waiting; on only once its question is answered.
    func setRemovesTranscribedAudio(_ on: Bool) {
        if on {
            if !settings.removesTranscribedAudio { askingToRemoveTranscribedAudio = true }
        } else {
            askingToRemoveTranscribedAudio = false
            settings.removesTranscribedAudio = false
            cancelAudioRemovals()
        }
    }

    func confirmRemovingTranscribedAudio() {
        askingToRemoveTranscribedAudio = false
        settings.removesTranscribedAudio = true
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

    /// The switch's question; `copiedTo` is the folder Auto-Export copies recordings to, nil when it copies them nowhere.
    nonisolated static func removingAudioQuestion(copiedTo folder: String?, bundle: Bundle = .main) -> String {
        if let folder {
            return String(localized: "From now on, a day after each new recording or file is transcribed, Parola deletes its audio, and its video if it has one, from your library. Auto-Export saves a copy of each recording in “\(folder)”. Files you added stay where they are. Until then, Details shows when the audio goes, with a button to keep it.", bundle: bundle)
        }
        return String(localized: "From now on, a day after each new recording or file is transcribed, Parola deletes its audio, and its video if it has one, from your library. Parola keeps your recordings nowhere else, so their sound is gone for good. Files you added stay where they are. Until then, Details shows when the audio goes, with a button to keep it.", bundle: bundle)
    }

    var removingAudioQuestion: String {
        let folder = settings.autoExportRecording ? settings.autoExportFolder.map { ($0.path as NSString).abbreviatingWithTildeInPath } : nil
        return Self.removingAudioQuestion(copiedTo: folder)
    }

    func audioRemovalDue(of id: LibraryEntry.ID) -> Date? {
        settings.removesTranscribedAudio ? pendingAudioRemovals[id]?.dueAt : nil
    }

    // MARK: - After a landing

    nonisolated static func wroteEverything(_ batch: ExportBatch) -> Bool {
        batch.problem == nil && batch.results.allSatisfy { $0.error == nil }
    }

    /// A transcript that can take its audio's place: it has words, no stretch of the audio was read as silence, and its language wasn't a guess, on any track of a merged conversation.
    nonisolated static func standsInForAudio(_ transcript: Transcript) -> Bool {
        transcript.skippedAudio == nil && transcript.languageDetection?.isAssumed != true && transcript.hasUnsureTrack != true
            && transcript.segments.contains { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    nonisolated static func audioFileStamp(_ file: URL) async -> AudioFileStamp? {
        try? await OffMain.io {
            let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
            guard let bytes = (attributes[.size] as? NSNumber)?.int64Value, bytes > 0,
                  let number = (attributes[.systemFileNumber] as? NSNumber)?.uint64Value else { return nil }
            return AudioFileStamp(bytes: bytes, fileNumber: number)
        }
    }

    /// Rules that would write a landing's transcript into an Auto-Export folder that isn't chosen: `exportTranscript` skips them and returns nothing.
    func autoExportRulesNeedMissingFolder(_ landing: RunLanding) -> Bool {
        guard settings.autoExportFolder == nil, sidecarRoute(audioSource: landing.audioSource, source: landing.source) == .autoExportFolder else {
            return false
        }
        let planned = AutoExportEngine.plannedPresets(
            rules: autoExportRules, sourceExtension: landing.audioSource?.pathExtension ?? "vtt", presets: exportPresets
        )
        return !planned.isEmpty
    }

    /// The whole rule: a new entry this launch's landing added, from a run that transcribed the whole of its own audio, whose stored
    /// transcript stands in for the audio and whose landing steps all wrote, with nothing else on the entry, loses its audio a day
    /// later. Everything else keeps it.
    func settleAudio(of entry: LibraryEntry, after landing: RunLanding, exportsWrote: Bool) async {
        guard landing.mayRemoveAudio, settings.removesTranscribedAudio, entriesLandedThisLaunch.contains(entry.id) else { return }
        guard exportsWrote else {
            keepAudio(of: entry.id)
            warn(Self.audioKeptForExportsNote(title: LibraryEntryDisplay.title(for: entry)), title: .audioKept)
            return
        }
        // Another landing of this entry is still at its steps: it decides when it ends.
        guard entriesFinishingLanding[entry.id] == nil else { return }
        guard let loaded = try? await library.load(entry.id), let name = loaded.entry.manifest.audioFilename,
              !name.isEmpty else { return }
        let stamp = await Self.audioFileStamp(loaded.entry.bundleURL.appendingPathComponent(name))
        guard settings.removesTranscribedAudio, !entriesKeepingAudio.contains(entry.id), entriesFinishingLanding[entry.id] == nil,
              loaded.entry.deletedAt == nil, loaded.entry.audioDeletedAt == nil, let stamp else { return }
        guard Self.standsInForAudio(loaded.document.transcript), micTrackRecords[entry.id] == nil, micTracksArriving[entry.id] == nil else {
            keepAudio(of: entry.id)
            return
        }
        pendingAudioRemovals[entry.id] = PendingAudioRemoval(
            entryID: entry.id, dueAt: audioRemovalNow().addingTimeInterval(Self.audioRemovalGrace),
            audioFilename: name, audioBytes: stamp.bytes, audioFileNumber: stamp.fileNumber
        )
        guard savePendingAudioRemovals() else { return }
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

    /// With the switch off, a list an earlier launch couldn't bring up to date or one that can't be read, what it left waiting is dropped and its audio stays.
    func loadPendingAudioRemovals() {
        let unsure = defaults.bool(forKey: Self.audioRemovalsUnsureKey)
        guard settings.removesTranscribedAudio, !unsure else {
            if dropAudioRemovalsFile(), unsure { defaults.removeObject(forKey: Self.audioRemovalsUnsureKey) }
            return
        }
        guard FileManager.default.fileExists(atPath: audioRemovalsFileURL.path) else { return }
        guard let data = try? Data(contentsOf: audioRemovalsFileURL),
              let rows = try? JSONDecoder().decode([PendingAudioRemoval].self, from: data) else {
            if !dropAudioRemovalsFile() { defaults.set(true, forKey: Self.audioRemovalsUnsureKey) }
            return
        }
        pendingAudioRemovals = Dictionary(rows.map { ($0.entryID, $0) }, uniquingKeysWith: { _, later in later })
    }

    /// When the list can't be written every removal is dropped, here and on disk; a file that won't go either is left for the next launch to drop.
    @discardableResult
    func savePendingAudioRemovals() -> Bool {
        let rows = pendingAudioRemovals.values.sorted { $0.dueAt < $1.dueAt }
        do {
            try JSONEncoder().encode(rows).write(to: audioRemovalsFileURL, options: .atomic)
            if defaults.bool(forKey: Self.audioRemovalsUnsureKey) { defaults.removeObject(forKey: Self.audioRemovalsUnsureKey) }
            return true
        } catch {
            ParolaLog.error(.library, "the audio waiting to be deleted could not be listed", [.error: .error(error)])
            pendingAudioRemovals = [:]
            audioRemovalTimer?.cancel()
            audioRemovalTimer = nil
            if !dropAudioRemovalsFile() { defaults.set(true, forKey: Self.audioRemovalsUnsureKey) }
            return false
        }
    }

    /// True once no list is left on disk.
    private func dropAudioRemovalsFile() -> Bool {
        try? FileManager.default.removeItem(at: audioRemovalsFileURL)
        return !FileManager.default.fileExists(atPath: audioRemovalsFileURL.path)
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
        await awaitTrimSettling()
        guard !isSweepingAudioRemovals else { return }
        guard settings.removesTranscribedAudio else {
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
        let stamp = await Self.audioFileStamp(loaded.entry.bundleURL.appendingPathComponent(name))
        let standsIn = Self.standsInForAudio(loaded.document.transcript)
        // The last look: from here to the store's delete nothing suspends, so nothing can start on the entry or keep it in between.
        let verdict = audioRemovalVerdict(on: row, entry: loaded.entry, audioFilename: name, stamp: stamp, standsIn: standsIn)
        guard verdict == .remove else { return verdict }
        if await removeAudio(of: row.entryID, flushing: false) != nil {
            ParolaLog.info(.library, "a transcript kept its audio past its day")
            return entryAudioIsBusy(row.entryID) ? .wait : .keep
        }
        return .remove
    }

    func audioRemovalVerdict(
        on row: PendingAudioRemoval, entry: LibraryEntry, audioFilename: String, stamp: AudioFileStamp?, standsIn: Bool
    ) -> AudioRemovalVerdict {
        guard settings.removesTranscribedAudio, pendingAudioRemovals[row.entryID] == row, !entriesKeepingAudio.contains(row.entryID) else {
            return .keep
        }
        guard entry.deletedAt == nil, entry.audioDeletedAt == nil, audioFilename == row.audioFilename,
              stamp == AudioFileStamp(bytes: row.audioBytes, fileNumber: row.audioFileNumber), standsIn else { return .keep }
        if micTrackRecords[row.entryID] != nil || micTracksArriving[row.entryID] != nil { return .keep }
        if libraryEntry(id: row.entryID) == nil || entryAudioIsBusy(row.entryID) || entryAudioIsPlaying(row.entryID)
            || hasUnsavedEdit(of: row.entryID) { return .wait }
        return .remove
    }

    private func hasUnsavedEdit(of id: LibraryEntry.ID) -> Bool {
        selectedEntryID == id && pendingTranscriptSaveTask != nil
    }
}
