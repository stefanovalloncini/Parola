import Foundation
import ParolaCore

private enum AgedAudioVerdict: Equatable, Sendable {
    case remove
    /// It may go at a later look.
    case wait
    /// Its days start anew.
    case keep
}

/// Delete audio after: audio goes once it is as old as the days the person agreed to for this library. Whatever can't be told keeps it.
@MainActor
@Observable
final class AudioRetentionController {
    /// nil until the person has agreed, and again once the setting is back at Never.
    private(set) var agreement: AudioRetentionAgreement?
    /// Nothing goes by age while it waits for an answer.
    private(set) var ask: AudioRetentionAsk?
    /// How far the read for a choice in Settings, or a delete, is; nil when neither runs.
    private(set) var progress: AudioRetentionProgress?
    /// Entries something keeps from both rules.
    @ObservationIgnored var isKept: @MainActor (LibraryEntry.ID) -> Bool = { _ in true }

    @ObservationIgnored private var listing: Task<Void, Never>?
    @ObservationIgnored private var loading: Task<Void, Never>?
    @ObservationIgnored private var timer: Task<Void, Never>?
    @ObservationIgnored private var fileWork: Task<Void, Never>?
    @ObservationIgnored private var looksOnItsOwn = false
    @ObservationIgnored private var isWorking = false
    /// When a look last found no yes here and nothing to ask about, so it reads the whole library for that once a day at most.
    @ObservationIgnored private var lookedInVainAt: Date?
    /// Rises each time the rule is turned off, so what was on its way before that is dropped.
    @ObservationIgnored private var timesTurnedOff = 0
    @ObservationIgnored private weak var host: (any AudioRemovalHost)?

    private let library: LibraryStore
    private let settings: UserSettings
    private let defaults: UserDefaults
    private let clock: any Clock<Duration>
    private let standIns: AudioRemovalController.StandIns

    init(
        library: LibraryStore, settings: UserSettings, defaults: UserDefaults, clock: any Clock<Duration>, standIns: AudioRemovalController.StandIns
    ) {
        self.library = library
        self.settings = settings
        self.defaults = defaults
        self.clock = clock
        self.standIns = standIns
    }

    func connect(to host: any AudioRemovalHost) {
        self.host = host
    }

    var agreementURL: URL {
        library.libraryURL.appendingPathComponent("audio-retention.json")
    }

    /// The last look is kept here too: a library put back from a backup brings an older agreement, which agrees to nothing.
    nonisolated static let lookedAtKey = "audioRetentionLookedAt"

    // MARK: - The setting

    /// The days in force: 0 until the person has agreed to them for this library, whatever the setting holds.
    var days: Int {
        guard let agreed = agreement?.days, agreed > 0, agreed <= settings.audioRetentionDays else { return 0 }
        return settings.audioRetentionDays
    }

    /// The picker's setter. Never takes effect at once and more days without a question; the first time and fewer days wait for the sheet's Delete Audio.
    @discardableResult
    func choose(days chosen: Int) -> Task<Void, Never>? {
        endListing()
        ask = nil
        guard chosen > 0 else {
            turnOff()
            return nil
        }
        guard AudioRetention.dayChoices.contains(chosen), chosen != days else { return nil }
        let task = Task { [weak self] in
            await self?.prepare(chosen)
            guard !Task.isCancelled else { return }
            self?.listing = nil
        }
        listing = task
        return task
    }

    private func prepare(_ chosen: Int) async {
        if days > 0, chosen > days, var longer = await readAgreement() {
            longer.days = chosen
            do {
                try Task.checkCancellation()
                try await save(longer)
                try Task.checkCancellation()
                settings.audioRetentionDays = chosen
            } catch is CancellationError {
                return
            } catch {
                host?.warn(FailureText.message(for: error), title: .libraryNotSaved)
            }
            return
        }
        guard await putUpAsk(days: chosen, reason: .chosen) == .unreadable, !Task.isCancelled else { return }
        host?.warn(String(localized: "Parola couldn't read your library, so nothing changed. Try again."), title: .somethingWentWrong)
    }

    /// Delete Audio on the sheet: the days are in force from now on, and the audio it listed goes.
    @discardableResult
    func agree() -> Task<Void, Never>? {
        guard host != nil, let ask, !isWorking else { return nil }
        self.ask = nil
        isWorking = true
        return Task {
            defer { isWorking = false }
            do {
                try await save(AudioRetentionAgreement(days: ask.days, lookedAt: ask.askedAt, counts: ask.counts))
            } catch is CancellationError {
                return
            } catch {
                host?.warn(String(localized: "The audio wasn't deleted. \(FailureText.message(for: error))"), title: .audioNotDeleted)
                return
            }
            settings.audioRetentionDays = ask.days
            startTimer()
            await remove(ask.recordings.map(\.id), days: ask.days)
        }
    }

    /// Not Now, and every other way the sheet closes: nothing goes. A choice in Settings leaves the setting as it was; a look's question sets it back to Never.
    func decline() {
        guard let ask else { return }
        self.ask = nil
        if ask.reason != .chosen { turnOff() }
    }

    /// Stop, beside the progress. A read for a choice just ends; a delete ends with the entry it is at, and the setting goes back to Never.
    func stop() {
        if listing == nil { turnOff() } else { endListing() }
    }

    private func endListing() {
        listing?.cancel()
        listing = nil
        progress = nil
    }

    private func turnOff() {
        timesTurnedOff += 1
        timer?.cancel()
        timer = nil
        agreement = nil
        settings.audioRetentionDays = 0
        dropAgreement()
    }

    /// Keep Audio on a row of the sheet, or anywhere while it is up.
    func leaveOut(_ ids: [LibraryEntry.ID]) {
        for id in ids { ask?.counts[id] = nil }
        ask?.recordings.removeAll { ids.contains($0.id) }
    }

    /// After Reset or an import has read the settings again.
    func settingsReloaded() {
        guard settings.audioRetentionDays == 0 else { return }
        endListing()
        ask = nil
        turnOff()
    }

    // MARK: - What was agreed to

    /// One after another, so turning the rule off can't be overtaken by a write that was on its way.
    @discardableResult
    private func inTurn<T: Sendable>(_ work: @escaping @Sendable () throws -> T) -> Task<T, any Error> {
        let earlier = fileWork
        let task = Task<T, any Error> {
            await earlier?.value
            return try await OffMain.io(work)
        }
        fileWork = Task { _ = try? await task.value }
        return task
    }

    /// Read from the disk each time, since another copy of Parola may have turned the rule off. Missing, unreadable or older than the last look known here: nil.
    private func readAgreement() async -> AudioRetentionAgreement? {
        let file = agreementURL
        let read = try? await inTurn { try JSONDecoder().decode(AudioRetentionAgreement.self, from: Data(contentsOf: file)) }.value
        guard let read, read.days > 0, let looked = defaults.object(forKey: Self.lookedAtKey) as? Date,
              read.lookedAt.timeIntervalSince(looked) > -1 else { return nil }
        return read
    }

    /// On disk first: what is in force here is always what the next launch reads.
    private func save(_ new: AudioRetentionAgreement) async throws {
        let turnedOff = timesTurnedOff
        let file = agreementURL
        do {
            try await inTurn { try JSONEncoder().encode(new).write(to: file, options: .atomic) }.value
        } catch {
            ParolaLog.error(.library, "the days audio is kept could not be saved", [.error: .error(error)])
            throw error
        }
        guard turnedOff == timesTurnedOff else { throw CancellationError() }
        defaults.set(new.lookedAt, forKey: Self.lookedAtKey)
        agreement = new
    }

    private func dropAgreement() {
        let file = agreementURL
        inTurn { try FileManager.default.removeItem(at: file) }
    }

    /// At launch. With the setting at Never, what was agreed to before goes.
    func load() {
        guard settings.audioRetentionDays > 0 else {
            dropAgreement()
            return
        }
        loading = Task {
            let turnedOff = timesTurnedOff
            let read = await readAgreement()
            if agreement == nil, turnedOff == timesTurnedOff { agreement = read }
        }
    }

    // MARK: - The look a day

    /// At launch, once the mic tracks that waited for their entries are in and the library list has landed; then an hourly timer sees when a day has passed.
    func start() {
        looksOnItsOwn = true
        guard settings.audioRetentionDays > 0 else { return }
        startTimer()
        Task { [weak self] in
            await self?.loading?.value
            await self?.host?.micTrackFolds?.value
            await self?.host?.libraryRefreshTask?.value
            await self?.look()
        }
    }

    private func startTimer() {
        timer?.cancel()
        timer = nil
        guard looksOnItsOwn else { return }
        let clock = clock
        timer = Task { [weak self] in
            while true {
                try? await Task.sleep(for: .seconds(60 * 60), clock: clock)
                guard !Task.isCancelled, let self else { return }
                // Its own task: turning the rule off cancels this one, and a cancel must not reach a removal halfway.
                Task { await self.look() }
            }
        }
    }

    /// Once a day, takes the audio that has come of age. Only what the last look foresaw goes quietly; anything more, a gap long enough to
    /// be a clock that jumped, or no yes for this library puts up the sheet and takes nothing.
    func look() async {
        let now = standIns.now()
        guard host != nil, settings.audioRetentionDays > 0, ask == nil, listing == nil, !isWorking else { return }
        isWorking = true
        defer { isWorking = false }
        let wanted = settings.audioRetentionDays
        guard var known = await readAgreement(), known.days <= wanted else {
            agreement = nil
            if let lookedInVainAt, (0..<AudioRetention.day).contains(now.timeIntervalSince(lookedInVainAt)) { return }
            if await putUpAsk(days: wanted, reason: .notAgreed) != .up { lookedInVainAt = now }
            return
        }
        guard settings.audioRetentionDays == wanted else { return }
        agreement = known
        let gap = now.timeIntervalSince(known.lookedAt)
        guard gap >= 0 else {
            // The clock went back since the last look: the day counts from here.
            known.lookedAt = now
            try? await save(known)
            return
        }
        guard gap >= AudioRetention.day else { return }
        await host?.awaitTrimSettling()
        guard var counts = await counts(at: now, since: known) else { return }
        var due = AudioRetention.due(counts, after: wanted, by: now)
        let foreseen = AudioRetention.due(known.counts, after: wanted, by: known.lookedAt.addingTimeInterval(AudioRetention.foresight))
        if !due.isEmpty, gap > AudioRetention.longestQuietGap || !Set(foreseen).isSuperset(of: due) {
            guard await putUpAsk(days: wanted, reason: .unforeseen) == .nothingToList else { return }
            // None of them can go, so their days start anew.
            for id in due { counts[id] = nil }
            due = []
        }
        guard settings.audioRetentionDays == wanted, ask == nil, listing == nil else { return }
        do {
            // Written before anything goes, so a crash halfway leaves the rest to the next look.
            try await save(AudioRetentionAgreement(days: wanted, lookedAt: now, counts: counts))
        } catch {
            return
        }
        await remove(due, days: wanted)
    }

    private enum AskOutcome {
        case up, nothingToList, unreadable, dropped
    }

    /// Reads which recordings the days would take and puts the sheet up. A look with none to list asks nothing.
    private func putUpAsk(days: Int, reason: AudioRetentionAsk.Reason) async -> AskOutcome {
        await host?.awaitTrimSettling()
        let askedAt = standIns.now()
        guard var counts = await counts(at: askedAt, since: reason == .notAgreed ? nil : agreement) else { return .unreadable }
        let due = AudioRetention.due(counts, after: days, by: askedAt)
        let recordings = await recordings(due, reports: reason == .chosen)
        guard host != nil, !Task.isCancelled else { return .dropped }
        if reason != .chosen {
            guard settings.audioRetentionDays == days, ask == nil, listing == nil else { return .dropped }
            guard !recordings.isEmpty else { return .nothingToList }
        }
        // Audio the sheet doesn't list never goes on its yes: its days start anew.
        let listed = Set(recordings.map(\.id))
        for id in due where !listed.contains(id) { counts[id] = nil }
        ask = AudioRetentionAsk(reason: reason, days: days, askedAt: askedAt, counts: counts, recordings: recordings.filter { !isKept($0.id) })
        return .up
    }

    /// When the days of each entry that may go began; nil when the library or the list of kept audio can't be read.
    private func counts(
        at now: Date, since known: AudioRetentionAgreement?
    ) async -> [LibraryEntry.ID: AudioRetentionAgreement.Count]? {
        guard let entries = await library.listIfRead(), let kept = await library.keptAudio() else { return nil }
        let counted = entries.filter { AudioRetention.takes($0) && !kept.contains($0.id) }
        let files = try? await OffMain.io {
            counted.reduce(into: [LibraryEntry.ID: UInt64]()) { $0[$1.id] = Self.ownFile(of: $1) }
        }
        guard let files else { return nil }
        var counts: [LibraryEntry.ID: AudioRetentionAgreement.Count] = [:]
        for entry in counted {
            guard let file = files[entry.id] else { continue }
            counts[entry.id] = AudioRetention.count(for: entry, file: file, in: known, at: now)
        }
        return counts
    }

    /// The entries of these whose transcript is proved to take its audio's place, as the sheet lists them.
    private func recordings(_ ids: [LibraryEntry.ID], reports: Bool) async -> [AudioRetentionAsk.Recording] {
        var found: [AudioRetentionAsk.Recording] = []
        for (index, id) in ids.enumerated() {
            guard !Task.isCancelled else { return found }
            if reports { progress = AudioRetentionProgress(step: .reading, done: index, total: ids.count) }
            guard let loaded = try? await library.load(id), await mayTakeItsPlace(loaded) else { continue }
            let bundle = loaded.entry.bundleURL
            guard let bytes = try? await OffMain.io({ LibraryStore.mediaBytes(in: bundle) }) else { continue }
            found.append(AudioRetentionAsk.Recording(
                id: id, title: LibraryEntryDisplay.listTitle(for: loaded.entry, showsAITitle: settings.showAITitles),
                date: loaded.entry.createdAt, bytes: bytes
            ))
        }
        if reports, !Task.isCancelled { progress = nil }
        return found
    }

    /// Whether the words are proved to be all the audio holds, and reach the end of the file itself, not of the length the entry was given.
    private func mayTakeItsPlace(_ loaded: LoadedEntry) async -> Bool {
        let transcript = loaded.document.transcript
        guard AudioRetention.isProved(transcript, of: loaded.entry), AudioRemovalController.standsInForAudio(transcript),
              let file = loaded.document.audioURL, let audio = await standIns.measure(file) else { return false }
        return AudioRetention.reachesTheEnd(transcript, of: audio)
    }

    nonisolated static func measured(_ file: URL) async -> AudioRetention.Measured? {
        let tracks = await AudioTrackList.load(from: file)
        let length = await AsyncTimeout.run(FileReadDeadline.header) { await FileAudioSource(url: file).estimatedDuration() }
        guard let seconds = length ?? nil, seconds.isFinite, seconds > 0 else { return nil }
        return AudioRetention.Measured(seconds: seconds, audioTracks: tracks.count)
    }

    /// The number the entry's audio file has on its disk; nil unless it is a file of the entry's own, not a link to one outside the library.
    private nonisolated static func ownFile(of entry: LibraryEntry) -> UInt64? {
        guard let name = entry.manifest.audioFilename, name.hasPrefix("audio."), !name.contains("/") else { return nil }
        let manager = FileManager.default
        guard let folder = try? manager.attributesOfItem(atPath: entry.bundleURL.path),
              folder[.type] as? FileAttributeType == .typeDirectory,
              let file = try? manager.attributesOfItem(atPath: entry.bundleURL.appendingPathComponent(name).path),
              file[.type] as? FileAttributeType == .typeRegular,
              let bytes = (file[.size] as? NSNumber)?.int64Value, bytes > 0 else { return nil }
        return (file[.systemFileNumber] as? NSNumber)?.uint64Value
    }

    // MARK: - The delete

    private func remove(_ ids: [LibraryEntry.ID], days: Int) async {
        var removed = 0
        var freed: Int64 = 0
        var startAnew: [LibraryEntry.ID] = []
        for (index, id) in ids.enumerated() {
            guard let host, self.days == days, ask == nil, listing == nil else { break }
            progress = AudioRetentionProgress(step: .deleting, done: index, total: ids.count)
            let (verdict, bytes) = await remove(id, days: days, host: host)
            switch verdict {
            case .remove:
                removed += 1
                freed += bytes
            case .keep: startAnew.append(id)
            case .wait: break
            }
        }
        if listing == nil { progress = nil }
        if !startAnew.isEmpty, var agreement {
            for id in startAnew { agreement.counts[id] = nil }
            try? await save(agreement)
        }
        ParolaLog.info(.library, "audio past its days deleted", [.count: .int(removed), .bytes: .bytes(freed)])
    }

    private func remove(_ id: LibraryEntry.ID, days: Int, host: any AudioRemovalHost) async -> (AgedAudioVerdict, Int64) {
        guard let entry = host.libraryEntry(id: id), let counted = agreement?.counts[id] else { return (.wait, 0) }
        let bundle = entry.bundleURL
        let agreementFile = agreementURL
        let disk = try? await OffMain.io {
            // The transcript is on the disk itself before the audio goes, so a power cut can't take both.
            try DiskFlush.flush(bundle.appendingPathComponent("transcript.json"))
            return (
                file: Self.ownFile(of: entry), bytes: LibraryStore.mediaBytes(in: bundle), isOpen: LibraryStore.mediaIsOpen(in: bundle),
                isAgreed: FileManager.default.fileExists(atPath: agreementFile.path)
            )
        }
        guard let disk, disk.isAgreed, !disk.isOpen else { return (.wait, 0) }
        guard disk.file == counted.file else { return (.keep, 0) }
        // Its original or its trimmed copy is still in Recently Deleted, or that couldn't be read.
        guard await library.replacedCopiesHoldAudio(of: id) == false else { return (.wait, 0) }
        guard let loaded = try? await library.load(id) else { return (.wait, 0) }
        let takesItsPlace = await mayTakeItsPlace(loaded)
        // The last look: from here to the store's own nothing suspends, so nothing can start on the entry or keep it in between.
        let verdict = verdict(on: loaded, takesItsPlace: takesItsPlace, days: days, host: host)
        guard verdict == .remove else { return (verdict, 0) }
        if await host.removeAudio(of: id, flushing: false, judged: loaded.entry.manifest) != nil {
            ParolaLog.info(.library, "audio past its days stayed")
            return (.wait, 0)
        }
        return (.remove, disk.bytes)
    }

    private func verdict(on loaded: LoadedEntry, takesItsPlace: Bool, days: Int, host: any AudioRemovalHost) -> AgedAudioVerdict {
        let id = loaded.entry.id
        guard ask == nil, self.days == days, !isKept(id), let shown = host.libraryEntry(id: id) else { return .wait }
        guard takesItsPlace, AudioRetention.takes(loaded.entry), AudioRetention.takes(shown) else { return .keep }
        // Two transcripts of it still wait to be compared.
        if loaded.entry.manifest.previousTranscript != nil { return .wait }
        if host.entryIsOpen(id) || host.entryAudioIsPlaying(id) || host.entryAudioIsBusy(id, holdingSwap: false) { return .wait }
        return .remove
    }

    /// When the entry's audio goes: the first look after its days are over. nil for one that isn't known to go.
    func due(of entry: LibraryEntry, transcript: Transcript?) -> Date? {
        guard days > 0, let agreement, !isKept(entry.id), AudioRetention.takes(entry) else { return nil }
        if let transcript {
            guard AudioRetention.isProved(transcript, of: entry), AudioRemovalController.standsInForAudio(transcript) else { return nil }
        } else if entry.manifest.isFullTranscription != true {
            return nil
        }
        let known = agreement.counts[entry.id]?.from
        let start = known ?? (entry.addedAt >= agreement.lookedAt ? entry.addedAt : standIns.now())
        return max(
            start.addingTimeInterval(Double(days) * AudioRetention.day), agreement.lookedAt.addingTimeInterval(AudioRetention.day)
        )
    }
}
