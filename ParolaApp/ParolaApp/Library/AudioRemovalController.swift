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
    func landLibraryEntry(_ entry: LibraryEntry)
    // MARK: - Open entry
    var pendingTranscriptSaveTask: Task<Void, Never>? { get }
    func entryAudioIsBusy(_ id: LibraryEntry.ID, holdingSwap: Bool) -> Bool
    func entryAudioIsPlaying(_ id: LibraryEntry.ID) -> Bool
    func entryIsOpen(_ id: LibraryEntry.ID) -> Bool
    func removeAudio(of id: LibraryEntry.ID, flushing: Bool) async -> String?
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

/// Keep only the transcript, which deletes a new transcript's audio a day after it lands, and Delete audio after, which deletes the audio
/// of recordings once they are as old as the days agreed to. Something that keeps an entry's audio keeps it from both.
@MainActor
@Observable
final class AudioRemovalController {
    /// What a test puts in place of the wall clock the removals are due by.
    struct StandIns {
        var now: @MainActor () -> Date = { Date() }
    }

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
    /// What the person agreed to for this library; nil until they have, and again once the setting goes back to Never.
    private(set) var retentionRecord: AudioRetentionRecord?
    /// The recordings whose audio would go, waiting on an answer. Nothing goes by age while it is up.
    private(set) var retentionAsk: AudioRetentionAsk?
    /// Reads what a choice in Settings would take, for its sheet.
    private var retentionListing: Task<Void, Never>?
    @ObservationIgnored private var retentionTimer: Task<Void, Never>?
    @ObservationIgnored private var isLookingForOldAudio = false
    @ObservationIgnored private var isRemovingOldAudio = false
    @ObservationIgnored private var keepWrites: Task<Void, Never>?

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

    func audioRemovalDue(of id: LibraryEntry.ID) -> Date? {
        let afterADay = settings.removesTranscribedAudio ? pendingAudioRemovals[id]?.dueAt : nil
        return [afterADay, oldAudioDue(of: id)].compactMap { $0 }.min()
    }

    // MARK: - After a landing

    /// A transcript that can take its audio's place: it has words, no stretch of the audio was read as silence, and its language wasn't a guess, on any track of a merged conversation.
    private nonisolated static func standsInForAudio(_ transcript: Transcript) -> Bool {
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
        // A take cut short may hold words its transcript doesn't.
        if landing.kind == .salvagedTake, !landing.transcript.segments.isEmpty { setKeepsAudio(true, for: [entry.id]) }
        guard landing.mayRemoveAudio, settings.removesTranscribedAudio, entriesLandedThisLaunch.contains(entry.id) else { return }
        guard exportsWrote else {
            keepAudio(of: entry.id)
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

    /// Keep Audio and its undoing: in force here at once, then written in the entry, which holds it across launches. Audio let go again starts its days anew.
    @discardableResult
    func setKeepsAudio(_ keeps: Bool, for ids: [LibraryEntry.ID]) -> Task<Void, Never> {
        for id in ids {
            if keeps { keepAudio(of: id) } else { entriesKeepingAudio.remove(id) }
            retentionRecord?.countedFrom[id] = nil
            retentionAsk?.countedFrom[id] = nil
        }
        if keeps { retentionAsk?.recordings.removeAll { ids.contains($0.id) } }
        let earlier = keepWrites
        let writing = Task {
            await earlier?.value
            for id in ids {
                do {
                    let entry = try await library.setKeepsAudio(keeps, for: id)
                    host?.landLibraryEntry(entry)
                } catch LibraryStore.LibraryError.notFound {
                    continue
                } catch {
                    ParolaLog.error(.library, "an entry's choice to keep its audio was not saved", [.error: .error(error)])
                    host?.warn(FailureText.message(for: error), title: .libraryNotSaved)
                }
            }
        }
        keepWrites = writing
        return writing
    }

    /// The entry's audio was just deleted: were it put back from a backup, its days would start anew.
    func audioWasRemoved(from id: LibraryEntry.ID) {
        forgetAudioRemoval(of: id)
        guard retentionRecord?.countedFrom.removeValue(forKey: id) != nil, !isRemovingOldAudio, let record = retentionRecord else { return }
        try? adoptRetentionRecord(record)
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
        if await host.removeAudio(of: row.entryID, flushing: false) != nil {
            ParolaLog.info(.library, "a transcript kept its audio past its day")
            return host.entryAudioIsBusy(row.entryID, holdingSwap: false) ? .wait : .keep
        }
        return .remove
    }

    private func audioRemovalVerdict(
        on row: PendingAudioRemoval, entry: LibraryEntry, audioFilename: String, stamp: AudioFileStamp?, standsIn: Bool,
        host: any AudioRemovalHost
    ) -> AudioRemovalVerdict {
        guard settings.removesTranscribedAudio, pendingAudioRemovals[row.entryID] == row, !entriesKeepingAudio.contains(row.entryID) else {
            return .keep
        }
        guard entry.deletedAt == nil, entry.audioDeletedAt == nil, !entry.keepsAudio, audioFilename == row.audioFilename,
              stamp == AudioFileStamp(bytes: row.audioBytes, fileNumber: row.audioFileNumber), standsIn else { return .keep }
        if host.micTrackRecords[row.entryID] != nil || host.micTracksArriving[row.entryID] != nil { return .keep }
        if host.libraryEntry(id: row.entryID) == nil || host.entryAudioIsBusy(row.entryID, holdingSwap: false) || host.entryAudioIsPlaying(row.entryID)
            || hasUnsavedEdit(of: row.entryID, host: host) { return .wait }
        return .remove
    }

    private func hasUnsavedEdit(of id: LibraryEntry.ID, host: any AudioRemovalHost) -> Bool {
        host.selectedEntryID == id && host.pendingTranscriptSaveTask != nil
    }

    // MARK: - Audio as old as the days agreed to

    /// The days in force: 0 until the person has said yes to them for this library, whatever the setting holds.
    var audioRetentionDays: Int {
        guard let agreed = retentionRecord?.agreedDays, agreed > 0, agreed <= settings.audioRetentionDays else { return 0 }
        return settings.audioRetentionDays
    }

    /// Keep Audio is in an entry's menu only while audio goes by age: with the setting at Never there is nothing to keep it from.
    func offersKeepAudio(for entries: [LibraryEntry]) -> Bool {
        audioRetentionDays > 0 && entries.contains(where: AppModel.hasStoredAudio)
    }

    /// True while the recordings a choice in Settings would take are being read.
    var isListingOldAudio: Bool { retentionListing != nil }

    var audioRetentionFileURL: URL {
        library.libraryURL.appendingPathComponent("audio-retention.json")
    }

    /// The picker's setter. Never and a longer time take effect at once; the first time and a shorter one wait for the sheet's Delete Audio.
    @discardableResult
    func setAudioRetention(days: Int) -> Task<Void, Never>? {
        retentionListing?.cancel()
        retentionListing = nil
        retentionAsk = nil
        guard days > 0 else {
            turnOffAudioRetention()
            return nil
        }
        let current = audioRetentionDays
        guard AudioRetention.dayChoices.contains(days), days != current else { return nil }
        if current > 0, days > current, var record = retentionRecord {
            record.agreedDays = days
            do {
                try adoptRetentionRecord(record)
                settings.audioRetentionDays = days
            } catch {
                host?.warn(FailureText.message(for: error), title: .libraryNotSaved)
            }
            return nil
        }
        let listing = Task { [weak self] in
            await self?.askAboutOldAudio(days: days, origin: .settings)
            guard !Task.isCancelled else { return }
            self?.retentionListing = nil
        }
        retentionListing = listing
        return listing
    }

    /// Delete Audio on the sheet: the days are in force from now on, and the recordings it listed lose their audio.
    @discardableResult
    func confirmAudioRetention() -> Task<Void, Never>? {
        guard let host, let ask = retentionAsk else { return nil }
        retentionAsk = nil
        do {
            try adoptRetentionRecord(AudioRetentionRecord(agreedDays: ask.days, lookedAt: ask.askedAt, countedFrom: ask.countedFrom))
        } catch {
            host.warn(String(localized: "The audio wasn't deleted. \(FailureText.message(for: error))"), title: .audioNotDeleted)
            return nil
        }
        settings.audioRetentionDays = ask.days
        startRetentionTimer()
        return Task { await removeOldAudio(ask.recordings.map { (id: $0.id, file: $0.file) }, days: ask.days) }
    }

    /// Not Now, and every other way the sheet closes: nothing goes. A choice in Settings leaves the setting as it was; a look's question sets it back to Never.
    func declineAudioRetention() {
        guard let ask = retentionAsk else { return }
        retentionAsk = nil
        if ask.origin == .look { turnOffAudioRetention() }
    }

    /// Never: what was agreed to goes too, so the next choice asks again.
    private func turnOffAudioRetention() {
        retentionTimer?.cancel()
        retentionTimer = nil
        settings.audioRetentionDays = 0
        dropRetentionRecord()
    }

    private func dropRetentionRecord() {
        retentionRecord = nil
        try? FileManager.default.removeItem(at: audioRetentionFileURL)
    }

    /// After Reset or an import has read the settings again.
    func audioRetentionReloaded() {
        guard settings.audioRetentionDays == 0 else { return }
        retentionAsk = nil
        turnOffAudioRetention()
    }

    /// With the setting off, what was agreed to before is dropped. A record that is missing or can't be read agrees to nothing, so the next look asks.
    func loadAudioRetention() {
        guard settings.audioRetentionDays > 0 else {
            dropRetentionRecord()
            return
        }
        guard let data = try? Data(contentsOf: audioRetentionFileURL) else { return }
        retentionRecord = try? JSONDecoder().decode(AudioRetentionRecord.self, from: data)
    }

    /// On disk first: what is in force here is always what the next launch reads.
    private func adoptRetentionRecord(_ record: AudioRetentionRecord) throws {
        do {
            try JSONEncoder().encode(record).write(to: audioRetentionFileURL, options: .atomic)
        } catch {
            ParolaLog.error(.library, "the days recordings keep their audio could not be saved", [.error: .error(error)])
            throw error
        }
        retentionRecord = record
    }

    // MARK: - The look a day

    /// At launch, once the mic tracks that waited for their entries are in and the library list has landed; then the hourly timer sees when a day has passed.
    @discardableResult
    func startOldAudioLooks() -> Task<Void, Never>? {
        sweepsAudioRemovalsOnItsOwn = true
        guard settings.audioRetentionDays > 0 else { return nil }
        startRetentionTimer()
        return Task { [weak self] in
            await self?.host?.micTrackFolds?.value
            await self?.host?.libraryRefreshTask?.value
            await self?.lookForOldAudio()
        }
    }

    private func startRetentionTimer() {
        retentionTimer?.cancel()
        retentionTimer = nil
        guard sweepsAudioRemovalsOnItsOwn else { return }
        let clock = clock
        retentionTimer = Task { [weak self] in
            while true {
                try? await Task.sleep(for: .seconds(60 * 60), clock: clock)
                guard !Task.isCancelled, let self else { return }
                // Its own task: turning the setting off cancels this one, and a cancel must not reach a removal halfway.
                Task { await self.lookForOldAudio() }
            }
        }
    }

    /// Once a day, takes the audio that has come of age. What the last look saw coming goes quietly; days nobody agreed to here, many more
    /// recordings than that, or a gap long enough to be a clock that jumped, ask with the sheet and take nothing.
    func lookForOldAudio() async {
        // Not `now()`: the bridge's look ahead never reaches audio that goes by age.
        let now = standIns.now()
        guard host != nil, settings.audioRetentionDays > 0, retentionAsk == nil, retentionListing == nil, !isLookingForOldAudio else { return }
        isLookingForOldAudio = true
        defer { isLookingForOldAudio = false }
        let days = audioRetentionDays
        guard days > 0, var record = retentionRecord else {
            await askAboutOldAudio(days: settings.audioRetentionDays, origin: .look)
            return
        }
        let gap = now.timeIntervalSince(record.lookedAt)
        guard gap >= 0 else {
            // The clock went back since the last look: the day counts from here.
            record.lookedAt = now
            try? adoptRetentionRecord(record)
            return
        }
        guard gap >= AudioRetention.day else { return }
        await host?.awaitTrimSettling()
        var counted = await countedRecordings(at: now)
        var due = AudioRetention.due(counted, after: days, by: now)
        let foreseen = AudioRetention.due(record.countedFrom, after: days, by: record.lookedAt.addingTimeInterval(AudioRetention.foresight))
        if !due.isEmpty, gap > AudioRetention.longestQuietGap || due.count > foreseen.count + AudioRetention.unforeseenLimit {
            guard await !askAboutOldAudio(days: days, origin: .look) else { return }
            // None of them could be listed, so none goes: their days start anew.
            for id in due { counted[id] = nil }
            due = []
        }
        guard audioRetentionDays == days, retentionAsk == nil, retentionListing == nil else { return }
        do {
            try adoptRetentionRecord(AudioRetentionRecord(agreedDays: days, lookedAt: now, countedFrom: counted))
        } catch {
            return
        }
        await removeOldAudio(due.map { (id: $0, file: nil) }, days: days)
    }

    /// Reads which recordings the days would take and puts the sheet up; false when it didn't. A look that finds none to list asks nothing.
    @discardableResult
    private func askAboutOldAudio(days: Int, origin: AudioRetentionAsk.Origin) async -> Bool {
        await host?.awaitTrimSettling()
        let askedAt = standIns.now()
        var counted = await countedRecordings(at: askedAt)
        let due = AudioRetention.due(counted, after: days, by: askedAt)
        let recordings = await oldRecordings(due)
        // Audio the sheet doesn't list never goes on its yes: its days start anew.
        let listed = Set(recordings.map(\.id))
        for id in due where !listed.contains(id) { counted[id] = nil }
        guard host != nil, !Task.isCancelled else { return false }
        if origin == .look {
            guard !recordings.isEmpty, settings.audioRetentionDays == days, retentionAsk == nil, retentionListing == nil else { return false }
        }
        retentionAsk = AudioRetentionAsk(origin: origin, days: days, askedAt: askedAt, countedFrom: counted, recordings: recordings)
        return true
    }

    private func countedRecordings(at now: Date) async -> [LibraryEntry.ID: Date] {
        let entries = await library.list()
        var counted: [LibraryEntry.ID: Date] = [:]
        for entry in entries where AudioRetention.takes(entry) {
            counted[entry.id] = AudioRetention.countStart(of: entry, in: retentionRecord, at: now)
        }
        return counted
    }

    /// The entries of these whose transcript can take its audio's place, as the sheet lists them.
    private func oldRecordings(_ ids: [LibraryEntry.ID]) async -> [AudioRetentionAsk.Recording] {
        var found: [AudioRetentionAsk.Recording] = []
        for id in ids {
            guard !Task.isCancelled else { break }
            guard let loaded = try? await library.load(id), Self.standsInForAudio(loaded.document.transcript), Self.reachesTheEnd(loaded),
                  let file = await Self.ownAudioStamp(of: loaded.entry) else { continue }
            let bundle = loaded.entry.bundleURL
            let bytes = (try? await OffMain.io { LibraryStore.mediaBytes(in: bundle) }) ?? file.bytes
            found.append(AudioRetentionAsk.Recording(
                id: id, title: LibraryEntryDisplay.listTitle(for: loaded.entry, showsAITitle: settings.showAITitles),
                date: loaded.entry.createdAt, bytes: bytes, file: file
            ))
        }
        return found
    }

    /// Whether the words go on to the end of the recording, give or take a quiet minute or a tenth of it. A transcript that stops well before keeps its audio, and so does one of unknown length.
    private nonisolated static func reachesTheEnd(_ loaded: LoadedEntry) -> Bool {
        guard let seconds = loaded.entry.durationSeconds, seconds > 0,
              let end = loaded.document.transcript.segments.map(\.end).max() else { return false }
        return seconds - end <= max(60, seconds / 10)
    }

    /// The entry's audio as it is on disk; nil unless it is a file of the entry's own, not a link to one outside the library.
    private nonisolated static func ownAudioStamp(of entry: LibraryEntry) async -> AudioFileStamp? {
        guard let name = entry.manifest.audioFilename, name.hasPrefix("audio."), !name.contains("/") else { return nil }
        let bundle = entry.bundleURL
        let file = bundle.appendingPathComponent(name)
        let isItsOwn = try? await OffMain.io {
            let types = try [bundle, file].map { try FileManager.default.attributesOfItem(atPath: $0.path)[.type] as? FileAttributeType }
            return types == [.typeDirectory, .typeRegular]
        }
        guard isItsOwn == true else { return nil }
        return await audioFileStamp(file)
    }

    private func removeOldAudio(_ recordings: [(id: LibraryEntry.ID, file: AudioFileStamp?)], days: Int) async {
        guard let host else { return }
        isRemovingOldAudio = true
        var removed = 0
        var freed: Int64 = 0
        for recording in recordings {
            let (verdict, bytes) = await removeOldAudio(of: recording.id, as: recording.file, days: days, host: host)
            switch verdict {
            case .remove:
                removed += 1
                freed += bytes
            case .keep: retentionRecord?.countedFrom[recording.id] = nil
            case .wait: break
            }
        }
        isRemovingOldAudio = false
        if let retentionRecord { try? adoptRetentionRecord(retentionRecord) }
        ParolaLog.info(.library, "audio past its days deleted", [.count: .int(removed), .bytes: .bytes(freed)])
    }

    private func removeOldAudio(
        of id: LibraryEntry.ID, as listed: AudioFileStamp?, days: Int, host: any AudioRemovalHost
    ) async -> (AudioRemovalVerdict, Int64) {
        guard let entry = host.libraryEntry(id: id) else { return (.wait, 0) }
        guard let file = await Self.ownAudioStamp(of: entry), listed == nil || file == listed else { return (.keep, 0) }
        // Deleting an entry's audio takes that of its copies in Recently Deleted too, so it waits until they are gone.
        let holdsCopies = await library.replacedCopies(of: id).contains { AppModel.hasStoredAudio($0) }
        let bundle = entry.bundleURL
        let media = try? await OffMain.io {
            // The transcript is on the disk itself before the audio goes, so a power cut can't take both.
            try DiskFlush.flush(bundle.appendingPathComponent("transcript.json"))
            return (bytes: LibraryStore.mediaBytes(in: bundle), isOpen: LibraryStore.mediaIsOpen(in: bundle))
        }
        guard let media, !media.isOpen, !holdsCopies else { return (.wait, 0) }
        let loaded: LoadedEntry
        do {
            loaded = try await library.load(id)
        } catch LibraryStore.LibraryError.notFound {
            return (.keep, 0)
        } catch {
            return (.wait, 0)
        }
        // The last look: from here to the store's delete nothing suspends, so nothing can start on the entry or keep it in between.
        let verdict = oldAudioVerdict(on: loaded, days: days, host: host)
        guard verdict == .remove else { return (verdict, 0) }
        if await host.removeAudio(of: id, flushing: false) != nil {
            ParolaLog.info(.library, "a transcript kept its audio past its days")
            return (host.entryAudioIsBusy(id, holdingSwap: false) ? .wait : .keep, 0)
        }
        return (.remove, media.bytes)
    }

    private func oldAudioVerdict(on loaded: LoadedEntry, days: Int, host: any AudioRemovalHost) -> AudioRemovalVerdict {
        let id = loaded.entry.id
        guard retentionAsk == nil, audioRetentionDays == days, let shown = host.libraryEntry(id: id) else { return .wait }
        guard AudioRetention.takes(loaded.entry), AudioRetention.takes(shown), Self.standsInForAudio(loaded.document.transcript),
              Self.reachesTheEnd(loaded) else { return .keep }
        // Something kept it this launch, or two transcripts of it still wait to be compared.
        if entriesKeepingAudio.contains(id) || loaded.entry.manifest.previousTranscript != nil { return .wait }
        if host.entryIsOpen(id) || host.entryAudioIsPlaying(id) || host.entryAudioIsBusy(id, holdingSwap: false) { return .wait }
        return .remove
    }

    /// When the entry's audio goes by age: the first look after its days are over.
    private func oldAudioDue(of id: LibraryEntry.ID) -> Date? {
        let days = audioRetentionDays
        guard days > 0, let record = retentionRecord, !entriesKeepingAudio.contains(id), let entry = host?.libraryEntry(id: id),
              AudioRetention.takes(entry) else { return nil }
        let start = AudioRetention.countStart(of: entry, in: record, at: standIns.now())
        return max(start.addingTimeInterval(Double(days) * AudioRetention.day), record.lookedAt.addingTimeInterval(AudioRetention.day))
    }
}
