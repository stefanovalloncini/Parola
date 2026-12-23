import Foundation
import ParolaCore

/// The kinds of take Settings › Translation can translate on their own.
enum AutoTranslateTake: String, CaseIterable, Sendable {
    case files
    case meetings
    case recordings
    case watchedFolders
    case batch

    static let all = Set(allCases)

    static func parse(_ raw: String) -> Set<AutoTranslateTake> {
        Set(raw.split(separator: ",").compactMap { AutoTranslateTake(rawValue: String($0)) })
    }

    static func raw(_ takes: Set<AutoTranslateTake>) -> String {
        allCases.filter(takes.contains).map(\.rawValue).joined(separator: ",")
    }

    /// The take a landing counts as, from the entry it saved; nil for one that is never translated on its own.
    init?(_ kind: RunLanding.Kind, category: EntryCategory) {
        guard category != .dictation else { return nil }
        switch kind {
        case .file, .link, .subtitles, .captions, .backgroundRun:
            self = .files
        case .recording, .retriedTake, .livePass, .backgroundTake:
            self = category == .meeting ? .meetings : .recordings
        case .arrival, .backgroundArrival:
            self = .watchedFolders
        case .batchJob, .queuedLink:
            self = .batch
        case .salvagedTake, .audioOnlyTake, .rerun, .liveTake, .backgroundLiveTake:
            return nil
        }
    }
}

/// One spoken language's own choice in Settings › Translation: the language its transcripts go into, or nil to leave them as they are.
struct AutoTranslateRule: Hashable, Identifiable, Sendable {
    let source: String
    var target: String?

    var id: String { source }

    /// Stored as one JSON object from source to target, an empty target meaning none; anything unreadable is no rules.
    static func parse(_ json: String) -> [AutoTranslateRule] {
        guard let map = try? JSONDecoder().decode([String: String].self, from: Data(json.utf8)) else { return [] }
        return map.keys.sorted().map { AutoTranslateRule(source: $0, target: InstalledPairTranslator.target(map[$0])) }
    }

    static func json(_ rules: [AutoTranslateRule]) -> String {
        let map = Dictionary(rules.map { ($0.source, $0.target ?? "") }, uniquingKeysWith: { _, last in last })
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return (try? encoder.encode(map)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
    }
}

enum AutoTranslateEngine: String, CaseIterable, Sendable {
    case apple
    case ai
}

/// Translates landed entries one at a time, in landing order; queueing returns at once, so a batch never waits on it.
@MainActor
@Observable
final class AutoTranslationQueue {
    struct Job: Equatable, Sendable {
        let entryID: LibraryEntry.ID
        let target: String
        let engine: AutoTranslateEngine
    }

    struct Pair: Hashable, Sendable {
        let source: String
        let target: String
    }

    enum Outcome: Equatable, Sendable {
        case landed(TranscriptTranslation)
        case needsDownload(Pair)
        /// Nothing to do: the entry was already in the target language, already translated, or gone.
        case skipped
        case failed
        case timedOut
    }

    private(set) var current: Job?
    private(set) var pending: [Job] = []
    /// Entries whose language pair still needs its download, and the pair each waits on.
    private(set) var waitingForDownload: [LibraryEntry.ID: Pair] = [:]
    /// Entries whose automatic translation failed or ran too long, and the language each was after.
    private(set) var failedTargets: [LibraryEntry.ID: String] = [:]
    /// The pair the system is downloading at the user's ask.
    var downloading: Pair?

    /// Runs one job. AppModel sets it; a test can set its own.
    @ObservationIgnored var perform: (@MainActor (Job) async -> Outcome)?
    /// How long one call to the translator may take; past it the job stops and keeps what came back before.
    @ObservationIgnored var callTimeLimit: Duration = .seconds(120)
    /// Test seam: stands in for the system's answer on whether a pair is downloaded.
    @ObservationIgnored var pairStatusOverride: (@MainActor (Pair) -> InstalledPairTranslator.PairStatus)?
    /// The last landing's translated subtitles, still waiting on its translation or writing.
    @ObservationIgnored var lastExport: Task<Void, Never>?

    @ObservationIgnored private var runner: Task<Void, Never>?
    @ObservationIgnored private var finished: [LibraryEntry.ID: Outcome] = [:]
    @ObservationIgnored private var finishedOrder: [LibraryEntry.ID] = []
    @ObservationIgnored private var waiters: [LibraryEntry.ID: [CheckedContinuation<Outcome, Never>]] = [:]

    var isIdle: Bool { current == nil && pending.isEmpty }

    /// Queues an entry once; a second ask while it waits or runs changes nothing.
    func enqueue(_ job: Job) {
        guard !isQueuedOrRunning(job.entryID) else { return }
        forget(job.entryID)
        waitingForDownload[job.entryID] = nil
        failedTargets[job.entryID] = nil
        pending.append(job)
        guard runner == nil else { return }
        runner = Task { [weak self] in
            while let job = self?.takeNext() {
                let outcome = await self?.perform?(job) ?? .skipped
                self?.complete(job, with: outcome)
            }
        }
    }

    func isQueuedOrRunning(_ entryID: LibraryEntry.ID) -> Bool {
        job(for: entryID) != nil
    }

    func job(for entryID: LibraryEntry.ID) -> Job? {
        current?.entryID == entryID ? current : pending.first { $0.entryID == entryID }
    }

    /// How the entry's job ended, waiting for it when it is still queued or running; `.skipped` when it never was.
    func outcome(for entryID: LibraryEntry.ID) async -> Outcome {
        if let done = finished[entryID] { return done }
        guard isQueuedOrRunning(entryID) else { return .skipped }
        return await withCheckedContinuation { waiters[entryID, default: []].append($0) }
    }

    /// Drops the notice, and the entries waiting on that pair come back, to queue again once it is downloaded.
    func releaseWaiting(on pair: Pair) -> [LibraryEntry.ID] {
        let ids = waitingForDownload.filter { $0.value == pair }.map(\.key)
        for id in ids { waitingForDownload[id] = nil }
        return ids
    }

    func dismissNotice(for entryID: LibraryEntry.ID) {
        waitingForDownload[entryID] = nil
        failedTargets[entryID] = nil
    }

    /// Test mode: every pair reads as still to download, so a sandbox shows the notice on a Mac that has them all.
    func pretendsPairsNeedDownload(_ pretends: Bool) {
        guard pretends else {
            pairStatusOverride = nil
            return
        }
        pairStatusOverride = { _ in InstalledPairTranslator.PairStatus.needsDownload }
    }

    private func takeNext() -> Job? {
        guard !pending.isEmpty else {
            current = nil
            runner = nil
            return nil
        }
        current = pending.removeFirst()
        return current
    }

    private func complete(_ job: Job, with outcome: Outcome) {
        switch outcome {
        case .needsDownload(let pair): waitingForDownload[job.entryID] = pair
        case .failed, .timedOut: failedTargets[job.entryID] = job.target
        case .landed, .skipped: break
        }
        finished[job.entryID] = outcome
        finishedOrder.append(job.entryID)
        if finishedOrder.count > 64 { finished[finishedOrder.removeFirst()] = nil }
        for waiter in waiters.removeValue(forKey: job.entryID) ?? [] { waiter.resume(returning: outcome) }
    }

    private func forget(_ entryID: LibraryEntry.ID) {
        finished[entryID] = nil
        finishedOrder.removeAll { $0 == entryID }
    }
}
