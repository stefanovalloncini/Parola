import Foundation
import ParolaCore

/// An entry whose audio goes once its day is over, unless something keeps it first.
struct PendingAudioRemoval: Codable, Equatable, Sendable {
    let entryID: LibraryEntry.ID
    var dueAt: Date
    /// The audio as it was when the transcript landed: a mic track folded in or a replaced file changes it, and then it stays.
    let audioFilename: String
    let audioBytes: Int64
    /// The file's number on its disk: a copy brought back from a backup gets a new one, so restored audio stays.
    let audioFileNumber: UInt64
    /// Found so long past its day that the clock may have jumped, and given one more.
    var hadAnotherDay: Bool?
}

private struct AudioFileStamp: Equatable, Sendable {
    let bytes: Int64
    let fileNumber: UInt64
}

private enum AudioRemovalVerdict: Equatable, Sendable {
    case remove
    case wait
    case keep
}

/// What audio removal reads and calls on the rest of the app, each an existing member of `AppModel`.
@MainActor
protocol AudioRemovalHost: AnyObject {
    // MARK: - Library
    var selectedEntryID: LibraryEntry.ID? { get }
    var libraryRefreshTask: Task<Void, Never>? { get }
    func libraryEntry(id: LibraryEntry.ID) -> LibraryEntry?
    // MARK: - Open entry
    var pendingTranscriptSaveTask: Task<Void, Never>? { get }
    func entryAudioIsBusy(_ id: LibraryEntry.ID, holdingSwap: Bool) -> Bool
    func entryAudioIsPlaying(_ id: LibraryEntry.ID) -> Bool
    func entryIsOpen(_ id: LibraryEntry.ID) -> Bool
    func removeAudio(of id: LibraryEntry.ID, flushing: Bool, judged: ParolaDocument.Manifest?) async -> String?
    // MARK: - File runs
    var entriesFinishingLanding: [LibraryEntry.ID: Int] { get }
    // MARK: - Notices
    func warn(_ message: String, title: WarningTitle)
    // MARK: - Meeting microphone
    var micTrackRecords: [LibraryEntry.ID: MicTrackRecord] { get }
    var micTrackFolds: Task<Void, Never>? { get }
    // MARK: - Recovery
    var micTracksArriving: [LibraryEntry.ID: Int] { get }
    // MARK: - Trim
    func awaitTrimSettling() async
}

extension AppModel: AudioRemovalHost {}

/// Keep only the transcript: a new transcript's audio is deleted a day after it lands, unless something keeps it first.
/// It also holds what the person chose to keep, which `retention`, the rule for audio that goes by age, leaves alone too.
@MainActor
@Observable
final class AudioRemovalController {
    /// What a test puts in place of the wall clock the removals are due by, and of reading an audio file's length and tracks.
    struct StandIns {
        var now: @MainActor () -> Date = { Date() }
        var measure: @Sendable (URL) async -> AudioRetention.Measured? = { await AudioRetentionController.measured($0) }
    }

    @ObservationIgnored let retention: AudioRetentionController
    /// The entries whose audio the person chose to keep, as the library's own list holds them.
    private(set) var keptForGood: Set<LibraryEntry.ID> = []
    /// The last write of that list, which a quit waits for.
    @ObservationIgnored private(set) var keepWrites: Task<Void, any Error>?

    var askingToRemoveTranscribedAudio = false
    /// Entries whose audio goes when their day is over, by entry; the file in the library keeps them across a quit.
    private(set) var pendingAudioRemovals: [LibraryEntry.ID: PendingAudioRemoval] = [:]
    /// New entries this launch's landings added: the only ones whose audio a landing may schedule for removal.
    @ObservationIgnored private var entriesLandedThisLaunch: Set<LibraryEntry.ID> = []
    /// Entries something decided keep their audio: a run again, Keep Audio, a mic track, a step that failed, Recently Deleted.
    @ObservationIgnored private(set) var entriesKeepingAudio: Set<LibraryEntry.ID> = []
    @ObservationIgnored private var audioRemovalTimer: Task<Void, Never>?
    @ObservationIgnored private var sweepsAudioRemovalsOnItsOwn = false
    @ObservationIgnored private var isSweepingAudioRemovals = false
    @ObservationIgnored private var lookAhead: TimeInterval = 0
    @ObservationIgnored private weak var host: (any AudioRemovalHost)?

    private let library: LibraryStore
    private let settings: UserSettings
    private let defaults: UserDefaults
    private let clock: any Clock<Duration>
    private let standIns: StandIns

    init(library: LibraryStore, settings: UserSettings, defaults: UserDefaults, clock: any Clock<Duration>, standIns: StandIns = StandIns()) {
        self.library = library
        self.settings = settings
        self.defaults = defaults
        self.clock = clock
        self.standIns = standIns
        self.retention = AudioRetentionController(library: library, settings: settings, defaults: defaults, clock: clock, standIns: standIns)
        retention.isKept = { [weak self] in self?.isKept($0) ?? true }
    }

    static func make(for bootstrap: AppBootstrap, library: LibraryStore, settings: UserSettings, defaults: UserDefaults) -> AudioRemovalController {
        AudioRemovalController(
            library: library, settings: settings, defaults: defaults, clock: bootstrap.clock,
            standIns: bootstrap.audioRemovalStandIns ?? StandIns()
        )
    }

    func connect(to host: any AudioRemovalHost) {
        precondition(self.host == nil, "audio removal connects to its host once")
        self.host = host
        retention.connect(to: host)
    }

    /// The wall clock the removals are due by, moved ahead while the bridge's look runs.
    func now() -> Date {
        standIns.now().addingTimeInterval(lookAhead)
    }

    /// How long a new transcript keeps its audio, so one that came out wrong can still be transcribed again.
    nonisolated static let audioRemovalGrace: TimeInterval = 24 * 60 * 60
    /// How soon a due removal looks again at an entry that is playing or still in use.
    private nonisolated static let audioRemovalRetry: TimeInterval = 10 * 60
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

    /// When the entry's audio goes, by either rule. `transcript` is the entry's, where it is at hand: without it only a marked one is known to go by age.
    func audioRemovalDue(of id: LibraryEntry.ID, transcript: Transcript? = nil) -> Date? {
        let afterADay = settings.removesTranscribedAudio ? pendingAudioRemovals[id]?.dueAt : nil
        let byAge = host?.libraryEntry(id: id).flatMap { retention.due(of: $0, transcript: transcript) }
        return [afterADay, byAge].compactMap { $0 }.min()
    }

    // MARK: - After a landing

    /// A transcript that can take its audio's place: it has words, no stretch of the audio was read as silence, and its language wasn't a guess, on any track of a merged conversation.
    nonisolated static func standsInForAudio(_ transcript: Transcript) -> Bool {
        transcript.skippedAudio == nil && transcript.languageDetection?.isAssumed != true && transcript.hasUnsureTrack != true
            && transcript.segments.contains { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    private nonisolated static func audioFileStamp(_ file: URL) async -> AudioFileStamp? {
        try? await OffMain.io {
            let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
            guard let bytes = (attributes[.size] as? NSNumber)?.int64Value, bytes > 0,
                  let number = (attributes[.systemFileNumber] as? NSNumber)?.uint64Value else { return nil }
            return AudioFileStamp(bytes: bytes, fileNumber: number)
        }
    }

    func entryLanded(_ id: LibraryEntry.ID) {
        entriesLandedThisLaunch.insert(id)
    }

    /// The whole rule: a new entry this launch's landing added, from a run that transcribed the whole of its own audio, whose stored
    /// transcript stands in for the audio and whose landing steps all wrote, with nothing else on the entry, loses its audio a day
    /// later. Everything else keeps it.
    func settleAudio(of entry: LibraryEntry, after landing: RunLanding, exportsWrote: Bool) async {
        guard let host else { return }
        guard landing.mayRemoveAudio, settings.removesTranscribedAudio, entriesLandedThisLaunch.contains(entry.id) else { return }
        guard exportsWrote else {
            setKeepsAudio(true, for: [entry.id])
            host.warn(Self.audioKeptForExportsNote(title: LibraryEntryDisplay.title(for: entry)), title: .audioKept)
            return
        }
        // Another landing of this entry is still at its steps: it decides when it ends.
        guard host.entriesFinishingLanding[entry.id] == nil else { return }
        guard let loaded = try? await library.load(entry.id), let name = loaded.entry.manifest.audioFilename,
              !name.isEmpty else { return }
        let stamp = await Self.audioFileStamp(loaded.entry.bundleURL.appendingPathComponent(name))
        guard settings.removesTranscribedAudio, !entriesKeepingAudio.contains(entry.id), host.entriesFinishingLanding[entry.id] == nil,
              loaded.entry.deletedAt == nil, loaded.entry.audioDeletedAt == nil, let stamp else { return }
        guard Self.standsInForAudio(loaded.document.transcript), host.micTrackRecords[entry.id] == nil, host.micTracksArriving[entry.id] == nil else {
            keepAudio(of: entry.id)
            return
        }
        pendingAudioRemovals[entry.id] = PendingAudioRemoval(
            entryID: entry.id, dueAt: now().addingTimeInterval(Self.audioRemovalGrace),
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

    func isKept(_ id: LibraryEntry.ID) -> Bool {
        entriesKeepingAudio.contains(id) || keptForGood.contains(id)
    }

    /// Keep Audio and its undoing: in force here at once, then written in the library, which holds it across launches.
    @discardableResult
    func setKeepsAudio(_ keeps: Bool, for ids: [LibraryEntry.ID]) -> Task<Void, Never> {
        for id in ids {
            if keeps {
                keepAudio(of: id)
                keptForGood.insert(id)
            } else {
                entriesKeepingAudio.remove(id)
                keptForGood.remove(id)
            }
        }
        if keeps { retention.leaveOut(ids) }
        let earlier = keepWrites
        // Off the main actor: a quit waits for it with the main thread blocked.
        let writing = Task.detached { [library] in
            _ = await earlier?.result
            try await library.setKeepsAudio(keeps, for: ids)
        }
        keepWrites = writing
        return Task {
            do {
                try await writing.value
            } catch {
                ParolaLog.error(.library, "a choice to keep audio was not saved", [.error: .error(error)])
                host?.warn(FailureText.message(for: error), title: .libraryNotSaved)
            }
        }
    }

    func loadKeptAudio() {
        Task {
            let kept = await library.keptAudio() ?? []
            keptForGood.formUnion(kept)
        }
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
    private func savePendingAudioRemovals() -> Bool {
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
    @discardableResult
    func startAudioRemovalSweeps() -> Task<Void, Never>? {
        sweepsAudioRemovalsOnItsOwn = true
        guard !pendingAudioRemovals.isEmpty else { return nil }
        return Task { [weak self] in
            await self?.host?.micTrackFolds?.value
            await self?.host?.libraryRefreshTask?.value
            await self?.sweepAudioRemovals()
        }
    }

    private func armAudioRemovalTimer(retryingSoon: Bool = false) {
        audioRemovalTimer?.cancel()
        audioRemovalTimer = nil
        guard sweepsAudioRemovalsOnItsOwn, let next = pendingAudioRemovals.values.map(\.dueAt).min() else { return }
        let untilDue = next.timeIntervalSince(now())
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
    func sweepAudioRemovals(lookingAhead ahead: TimeInterval = 0) async {
        guard let host else { return }
        lookAhead += ahead
        defer { lookAhead -= ahead }
        await host.awaitTrimSettling()
        guard !isSweepingAudioRemovals else { return }
        guard settings.removesTranscribedAudio else {
            cancelAudioRemovals()
            return
        }
        isSweepingAudioRemovals = true
        var waiting = false
        let now = now()
        var doubted = false
        for row in pendingAudioRemovals.values where now.timeIntervalSince(row.dueAt) > ClockTrust.patience && row.hadAnotherDay != true {
            pendingAudioRemovals[row.entryID]?.dueAt = now.addingTimeInterval(Self.audioRemovalGrace)
            pendingAudioRemovals[row.entryID]?.hadAnotherDay = true
            doubted = true
        }
        if doubted { savePendingAudioRemovals() }
        for row in pendingAudioRemovals.values.sorted(by: { $0.dueAt < $1.dueAt }) where row.dueAt <= now {
            switch await removeDueAudio(row, host: host) {
            case .remove, .keep: forgetAudioRemoval(of: row.entryID)
            case .wait: waiting = true
            }
        }
        isSweepingAudioRemovals = false
        armAudioRemovalTimer(retryingSoon: waiting)
    }

    private func removeDueAudio(_ row: PendingAudioRemoval, host: any AudioRemovalHost) async -> AudioRemovalVerdict {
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
        let verdict = audioRemovalVerdict(on: row, entry: loaded.entry, audioFilename: name, stamp: stamp, standsIn: standsIn, host: host)
        guard verdict == .remove else { return verdict }
        if await host.removeAudio(of: row.entryID, flushing: false, judged: nil) != nil {
            ParolaLog.info(.library, "a transcript kept its audio past its day")
            return host.entryAudioIsBusy(row.entryID, holdingSwap: false) ? .wait : .keep
        }
        return .remove
    }

    private func audioRemovalVerdict(
        on row: PendingAudioRemoval, entry: LibraryEntry, audioFilename: String, stamp: AudioFileStamp?, standsIn: Bool,
        host: any AudioRemovalHost
    ) -> AudioRemovalVerdict {
        guard settings.removesTranscribedAudio, pendingAudioRemovals[row.entryID] == row, !isKept(row.entryID) else {
            return .keep
        }
        guard entry.deletedAt == nil, entry.audioDeletedAt == nil, audioFilename == row.audioFilename,
              stamp == AudioFileStamp(bytes: row.audioBytes, fileNumber: row.audioFileNumber), standsIn else { return .keep }
        if host.micTrackRecords[row.entryID] != nil || host.micTracksArriving[row.entryID] != nil { return .keep }
        if host.libraryEntry(id: row.entryID) == nil || host.entryAudioIsBusy(row.entryID, holdingSwap: false) || host.entryAudioIsPlaying(row.entryID)
            || hasUnsavedEdit(of: row.entryID, host: host) { return .wait }
        return .remove
    }

    private func hasUnsavedEdit(of id: LibraryEntry.ID, host: any AudioRemovalHost) -> Bool {
        host.selectedEntryID == id && host.pendingTranscriptSaveTask != nil
    }
}
