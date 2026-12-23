import Foundation
import Network
import Observation
import ParolaCore

/// One thing coming down to stay on this Mac: its place in line, how far it is and how fast it goes.
@MainActor
@Observable
final class Download: Identifiable {
    enum State: Equatable {
        case waiting, running, paused
        /// The connection has gone. It goes on by itself once it is back.
        case offline
        /// Only an expensive or limited connection is left, and nobody agreed to use it for this download.
        case metered
        /// The server was busy or broke off, and is left alone for a moment.
        case retrying
    }

    nonisolated let id: String
    let title: String
    let bytes: Int64
    /// Small and needed by something that waits, so it doesn't stand in line behind the big ones.
    let runsBeside: Bool
    fileprivate(set) var fraction: Double
    fileprivate(set) var state = State.waiting
    private(set) var secondsLeft: TimeInterval?
    fileprivate(set) var isCancelled = false
    /// The person agreed to an expensive or limited connection, for this download only.
    fileprivate(set) var usesAnyLine: Bool

    @ObservationIgnored private var pace = ETACalculator(rateWindow: 20)
    @ObservationIgnored fileprivate var work: Task<Void, any Error>?
    @ObservationIgnored fileprivate var hold: Task<Bool, Never>?
    @ObservationIgnored private var turn: CheckedContinuation<Void, Never>?

    fileprivate init(id: String, title: String, bytes: Int64, runsBeside: Bool, fraction: Double, usesAnyLine: Bool) {
        self.id = id
        self.title = title
        self.bytes = bytes
        self.runsBeside = runsBeside
        self.fraction = fraction
        self.usesAnyLine = usesAnyLine
    }

    /// It has its turn and waits for something other than the person.
    var isHeldUp: Bool { state == .offline || state == .metered || state == .retrying }

    var bytesPerSecond: Double? {
        guard let secondsLeft, secondsLeft > 0 else { return nil }
        return (1 - fraction) * Double(bytes) / secondsLeft
    }

    fileprivate func advance(to fraction: Double) {
        guard state == .running else { return }
        self.fraction = min(1, max(0, fraction))
        pace.observe(progress: self.fraction)
        secondsLeft = pace.remainingSeconds()
    }

    fileprivate func begin() {
        state = .running
        pace.reset()
        secondsLeft = nil
        wake()
    }

    fileprivate func holdUp(as held: State) {
        if state == .running || isHeldUp { state = held }
    }

    fileprivate func wake() {
        turn?.resume()
        turn = nil
    }

    fileprivate func waitForTurn() async {
        while !isCancelled, state == .waiting || state == .paused {
            await withCheckedContinuation { turn = $0 }
        }
    }

    fileprivate func stopWork() {
        work?.cancel()
        hold?.cancel()
        wake()
    }
}

/// Everything coming down from the network to stay on this Mac, one at a time in the order it was asked for: speech models,
/// language models and voices. Whoever asks words the failure; the lane keeps the place in line, Pause, and the wait for a connection it may use.
@MainActor
@Observable
final class DownloadLane {
    typealias Work = @Sendable (_ progress: @escaping @Sendable (Double) -> Void) async throws -> Void

    enum Line: Equatable, Sendable {
        case away, metered, open
    }

    /// What the network is good for, now and after each change.
    typealias Lines = @Sendable () -> AsyncStream<Line>
    typealias Sleep = @Sendable (_ seconds: Double) async -> Void

    /// With the connection up all along, this many tries that bring nothing end the download.
    static let fruitlessTries = 5
    /// A server that asks to be left alone for longer than this ends the download.
    static let longestPause = 3600.0

    private(set) var downloads: [Download] = []
    /// What was still coming down, not paused, when Parola last quit.
    @ObservationIgnored let unfinishedAtQuit: [String]
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let lines: Lines
    @ObservationIgnored private let sleep: Sleep

    private static let underWayKey = "downloadsUnderWay"

    init(
        defaults: UserDefaults, lines: @escaping Lines = DownloadLane.networkLines,
        sleep: @escaping Sleep = { try? await Task.sleep(for: .seconds($0)) }
    ) {
        self.defaults = defaults
        self.lines = lines
        self.sleep = sleep
        unfinishedAtQuit = defaults.stringArray(forKey: Self.underWayKey) ?? []
    }

    /// The one on the wire, or held up.
    var current: Download? {
        downloads.first { $0.state == .running } ?? downloads.first(where: \.isHeldUp)
    }

    func download(_ id: String) -> Download? {
        downloads.first { $0.id == id }
    }

    /// Waits for its turn, does `work` and returns when it is done. A pause ends `work` and starts it again on Resume, so `work` must go
    /// on from what it left. Throws `CancellationError` once cancelled, and what `work` threw when it failed for good.
    func run(
        _ id: String, title: String, bytes: Int64, from fraction: Double = 0, beside: Bool = false, onAnyLine: Bool = false,
        work: @escaping Work
    ) async throws {
        let download = Download(id: id, title: title, bytes: bytes, runsBeside: beside, fraction: fraction, usesAnyLine: onAnyLine)
        downloads.append(download)
        startNext()
        defer {
            downloads.removeAll { $0 === download }
            startNext()
        }
        try await withTaskCancellationHandler {
            try await carry(download, work)
        } onCancel: {
            Task { @MainActor in self.stop(download) }
        }
    }

    func pause(_ id: String) {
        guard let download = download(id), download.state != .paused else { return }
        download.state = .paused
        download.stopWork()
        if download.work == nil { startNext() }
    }

    /// Back in line, or at once another try for one that waits for the connection.
    func resume(_ id: String) {
        guard let download = download(id) else { return }
        if download.isHeldUp { return download.stopWork() }
        guard download.state == .paused else { return }
        download.state = .waiting
        startNext()
    }

    /// The person's yes to an expensive or limited connection, for this download only.
    func useAnyLine(_ id: String) {
        guard let download = download(id) else { return }
        download.usesAnyLine = true
        if download.state == .metered { download.stopWork() }
    }

    /// What a run fetched itself meanwhile has nothing left to download, so its place in line is done whatever it waits for.
    func letThrough(_ here: Set<String>) {
        for download in downloads where here.contains(download.id) && (download.state == .paused || download.isHeldUp) {
            useAnyLine(download.id)
            resume(download.id)
        }
    }

    func cancel(_ id: String) {
        if let download = download(id) { stop(download) }
    }

    func cancelAll() {
        downloads.forEach(stop)
    }

    private func stop(_ download: Download) {
        download.isCancelled = true
        download.stopWork()
    }

    private func carry(_ download: Download, _ work: @escaping Work) async throws {
        var fruitless = 0
        while true {
            await download.waitForTurn()
            guard !download.isCancelled else { throw CancellationError() }
            await waitForLine(download)
            guard !download.isCancelled else { throw CancellationError() }
            guard download.state == .running else { continue }
            let before = download.fraction
            do {
                let task = Task {
                    try await MeteredLines.$allowed.withValue(download.usesAnyLine) {
                        try await work { fraction in Task { @MainActor in download.advance(to: fraction) } }
                    }
                }
                download.work = task
                defer { download.work = nil }
                return try await task.value
            } catch {
                guard !download.isCancelled else { throw CancellationError() }
                if download.state != .running {
                    startNext()
                    continue
                }
                let asked = ModelDownloadFailure.retryAfter(error) ?? 0
                guard ModelDownloadFailure.isWorthAnotherTry(error), asked <= Self.longestPause else { throw error }
                fruitless = download.fraction > before ? 1 : fruitless + 1
                guard fruitless <= Self.fruitlessTries else { throw error }
                if await waitForLine(download, pausing: max(asked, Double(min(60, 2 << fruitless)))) { fruitless = 0 }
            }
        }
    }

    /// Holds a download up while there is no line for it. When there was one all along it pauses for `seconds`, or lets a first try go
    /// ahead. True when there was none.
    @discardableResult
    private func waitForLine(_ download: Download, pausing seconds: Double? = nil) async -> Bool {
        let hold = Task { [lines, sleep] in
            var wasAway = false
            for await line in lines() {
                let isUsable = line == .open || line == .metered && download.usesAnyLine
                guard !isUsable, line == .metered || wasAway || seconds != nil else { break }
                wasAway = true
                download.holdUp(as: line == .metered ? .metered : .offline)
            }
            if !wasAway, let seconds {
                download.holdUp(as: .retrying)
                await sleep(seconds)
            }
            return wasAway
        }
        download.hold = hold
        let wasAway = await hold.value
        download.hold = nil
        if download.isHeldUp { download.state = .waiting }
        if download.state != .running { startNext() }
        return wasAway
    }

    /// One at a time, but for the small ones. A download that waits for Wi-Fi lets one pass that the person agreed to have now.
    private func startNext() {
        for download in downloads where download.runsBeside && download.state == .waiting && download.work == nil { download.begin() }
        let line = downloads.filter { !$0.runsBeside }
        if !line.contains(where: { $0.state == .running || $0.work != nil }) {
            let held = line.first(where: \.isHeldUp)
            if held == nil || held?.state == .metered {
                line.first { $0.state == .waiting && (held == nil || $0.usesAnyLine) }?.begin()
            }
        }
        defaults.set(downloads.filter { $0.state != .paused && !$0.isCancelled }.map(\.id), forKey: Self.underWayKey)
    }

    nonisolated static func networkLines() -> AsyncStream<Line> {
        AsyncStream { continuation in
            let monitor = NWPathMonitor()
            monitor.pathUpdateHandler = { path in
                continuation.yield(path.status != .satisfied ? .away : path.isExpensive || path.isConstrained ? .metered : .open)
            }
            continuation.onTermination = { _ in monitor.cancel() }
            monitor.start(queue: .global(qos: .utility))
        }
    }

    /// Whether only an expensive or limited connection is there right now.
    func isMetered() async -> Bool {
        for await line in lines() { return line == .metered }
        return false
    }
}
