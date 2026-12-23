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
    }

    nonisolated let id: String
    let title: String
    let bytes: Int64
    fileprivate(set) var fraction: Double
    fileprivate(set) var state = State.waiting
    private(set) var secondsLeft: TimeInterval?
    fileprivate(set) var isCancelled = false

    @ObservationIgnored private var pace = ETACalculator(rateWindow: 20)
    @ObservationIgnored fileprivate var work: Task<Void, any Error>?
    @ObservationIgnored fileprivate var hold: Task<Bool, Never>?
    @ObservationIgnored private var turn: CheckedContinuation<Void, Never>?

    fileprivate init(id: String, title: String, bytes: Int64, fraction: Double) {
        self.id = id
        self.title = title
        self.bytes = bytes
        self.fraction = fraction
    }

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
/// language models and voices. Whoever asks words the failure; the lane keeps the place in line, Pause, and the wait for a connection that has gone.
@MainActor
@Observable
final class DownloadLane {
    typealias Work = @Sendable (_ progress: @escaping @Sendable (Double) -> Void) async throws -> Void

    /// Returns once the connection is worth another try, and whether it had been away; `tries` counts the ones that brought nothing.
    typealias Reconnect = @Sendable (_ tries: Int) async -> Bool

    /// With the connection up all along, this many tries that bring nothing end the download.
    static let fruitlessTries = 5

    private(set) var downloads: [Download] = []
    /// What was still coming down, not paused, when Parola last quit.
    @ObservationIgnored let unfinishedAtQuit: [String]
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let reconnect: Reconnect

    private static let underWayKey = "downloadsUnderWay"

    init(defaults: UserDefaults, reconnect: @escaping Reconnect = DownloadLane.connection) {
        self.defaults = defaults
        self.reconnect = reconnect
        unfinishedAtQuit = defaults.stringArray(forKey: Self.underWayKey) ?? []
    }

    /// The one on the wire, or held up by a connection that has gone.
    var current: Download? {
        downloads.first { $0.state == .running || $0.state == .offline }
    }

    func download(_ id: String) -> Download? {
        downloads.first { $0.id == id }
    }

    /// Waits for its turn, does `work` and returns when it is done. A pause ends `work` and starts it again on Resume, so `work` must go
    /// on from what it left. Throws `CancellationError` once cancelled, and what `work` threw when it failed for good.
    func run(_ id: String, title: String, bytes: Int64, from fraction: Double = 0, work: @escaping Work) async throws {
        let download = Download(id: id, title: title, bytes: bytes, fraction: fraction)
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
        if download.state == .offline { return download.stopWork() }
        guard download.state == .paused else { return }
        download.state = .waiting
        startNext()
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
            let before = download.fraction
            do {
                let task = Task { try await work { fraction in Task { @MainActor in download.advance(to: fraction) } } }
                download.work = task
                defer { download.work = nil }
                return try await task.value
            } catch {
                guard !download.isCancelled else { throw CancellationError() }
                if download.state != .running {
                    startNext()
                    continue
                }
                guard ModelDownloadFailure.isConnectionLoss(error) else { throw error }
                fruitless = download.fraction > before ? 1 : fruitless + 1
                guard fruitless <= Self.fruitlessTries else { throw error }
                if await waitForConnection(download, tries: fruitless) { fruitless = 0 }
            }
        }
    }

    private func waitForConnection(_ download: Download, tries: Int) async -> Bool {
        download.state = .offline
        let hold = Task { [reconnect] in await reconnect(tries) }
        download.hold = hold
        let wasAway = await hold.value
        download.hold = nil
        if download.state == .offline { download.begin() } else { startNext() }
        return wasAway
    }

    private func startNext() {
        if current == nil, !downloads.contains(where: { $0.work != nil }) {
            downloads.first { $0.state == .waiting }?.begin()
        }
        defaults.set(downloads.filter { $0.state != .paused && !$0.isCancelled }.map(\.id), forKey: Self.underWayKey)
    }

    /// Waits a little longer after each try that brought nothing, then for as long as the Mac has no network.
    nonisolated static func connection(after tries: Int) async -> Bool {
        try? await Task.sleep(for: .seconds(min(60, 2 << min(tries, 5))))
        var wasAway = false
        for await path in NWPathMonitor() {
            if path.status == .satisfied { break }
            wasAway = true
        }
        return wasAway
    }
}
