import AppKit
import Foundation
import ParolaCore

/// Listens to Core Audio for the apps that keep the microphone on and play sound, and tells the detector what that makes of them. The reads run on a queue of their own; nothing here polls.
@MainActor
final class CallWatcher {
    typealias Handler = @MainActor (_ events: [CallTracker.Event], _ micUsers: [CallActivity.Owner]?, _ quit: Bool) -> Void

    private let watched: Set<String>
    private let ownPID: Int32
    private let snapshot: @Sendable () -> [AudioProcessInfo]
    private let appBundleID: @MainActor (Int32) -> String?
    private let handler: Handler
    private let readQueue = DispatchQueue(label: "com.parola.call-watch", qos: .utility)
    private var tracker = CallTracker()
    private var stopObserving: (@Sendable () -> Void)?
    private var wake: Task<Void, Never>?
    private var bundleIDs: [Int32: String?] = [:]
    private var session = 0

    init(
        watched: Set<String>,
        ownPID: Int32 = ProcessInfo.processInfo.processIdentifier,
        snapshot: @escaping @Sendable () -> [AudioProcessInfo] = { AudioProcessSnapshot.current() },
        appBundleID: @escaping @MainActor (Int32) -> String? = { NSRunningApplication(processIdentifier: $0)?.bundleIdentifier },
        handler: @escaping Handler
    ) {
        self.watched = watched
        self.ownPID = ownPID
        self.snapshot = snapshot
        self.appBundleID = appBundleID
        self.handler = handler
    }

    func start() {
        guard stopObserving == nil else { return }
        session += 1
        let session = session
        let snapshot = snapshot
        stopObserving = AudioActivityObserver.observe(on: readQueue) { [weak self] in
            let processes = snapshot()
            let at = ContinuousClock.now
            Task { @MainActor in self?.ingest(processes, at: at, session: session) }
        }
    }

    func stop() {
        stopObserving?()
        stopObserving = nil
        wake?.cancel()
        wake = nil
        tracker = CallTracker()
        bundleIDs = [:]
    }

    /// The app quit: its call is over at once.
    func quit(_ app: String) {
        let events = tracker.quit(app)
        scheduleWake()
        if !events.isEmpty { handler(events, nil, true) }
    }

    private func ingest(_ processes: [AudioProcessInfo], at now: ContinuousClock.Instant, session: Int) {
        guard stopObserving != nil, session == self.session else { return }
        bundleIDs = bundleIDs.filter { pid, _ in processes.contains { $0.responsiblePID == pid } }
        let reading = CallActivity.reading(of: processes, watched: watched, ownPID: ownPID) { [self] pid in
            if let known = bundleIDs[pid] { return known }
            let found = appBundleID(pid)
            bundleIDs[pid] = .some(found)
            return found
        }
        let events = tracker.update(micHolders: reading.micHolders, players: reading.players, at: now)
        scheduleWake()
        handler(events, reading.micUsers, false)
    }

    /// A call about to start or end needs a fresh reading at its deadline, whether or not Core Audio says anything.
    private func scheduleWake() {
        wake?.cancel()
        wake = nil
        guard let deadline = tracker.nextDeadline else { return }
        wake = Task { [weak self] in
            try? await ContinuousClock().sleep(until: deadline)
            guard !Task.isCancelled else { return }
            self?.readNow()
        }
    }

    private func readNow() {
        let session = session
        let snapshot = snapshot
        readQueue.async { [weak self] in
            let processes = snapshot()
            let at = ContinuousClock.now
            Task { @MainActor in self?.ingest(processes, at: at, session: session) }
        }
    }
}
