import Foundation
import ParolaCore

/// Tells `CallYield` when another app is in a call, and listens to Core Audio only while a long file run decodes. Nothing here polls.
@MainActor
final class CallYieldWatcher {
    typealias Observe = (DispatchQueue, @escaping @Sendable () -> Void) -> @Sendable () -> Void

    private let yield: CallYield
    private let ownPID: Int32
    private let snapshot: @Sendable () -> [AudioProcessInfo]
    private let observe: Observe
    private let readQueue = DispatchQueue(label: "com.parola.call-yield", qos: .utility)
    private var microphone = SharedMicrophone()
    private var stopObserving: (@Sendable () -> Void)?
    private var wake: Task<Void, Never>?
    private var session = 0

    init(
        yield: CallYield,
        ownPID: Int32 = ProcessInfo.processInfo.processIdentifier,
        snapshot: @escaping @Sendable () -> [AudioProcessInfo] = { AudioProcessSnapshot.current() },
        observe: @escaping Observe = { AudioActivityObserver.observe(on: $0, $1) }
    ) {
        self.yield = yield
        self.ownPID = ownPID
        self.snapshot = snapshot
        self.observe = observe
    }

    var isListening: Bool { stopObserving != nil }

    func runsChanged(decoding: Bool) {
        decoding ? start() : stop()
    }

    private func start() {
        guard stopObserving == nil else { return }
        session += 1
        let session = session
        let snapshot = snapshot
        stopObserving = observe(readQueue) { [weak self] in
            let processes = snapshot()
            let at = ContinuousClock.now
            Task { @MainActor in self?.ingest(processes, at: at, session: session) }
        }
    }

    private func stop() {
        guard let stopObserving else { return }
        stopObserving()
        self.stopObserving = nil
        wake?.cancel()
        wake = nil
        microphone = SharedMicrophone()
        yield.setCallActive(false)
    }

    func ingest(_ processes: [AudioProcessInfo], at now: ContinuousClock.Instant, session: Int? = nil) {
        guard stopObserving != nil, session == nil || session == self.session else { return }
        let callers = CallActivity.callers(in: processes, ownPID: ownPID)
        if microphone.update(othersInCall: !callers.isEmpty, at: now) {
            if microphone.inUse {
                let apps = TokenList(callers.map { CallerToken(bundleID: $0.bundleID) })
                ParolaLog.notice(.audioCapture, "file runs slow down: a call in \(apps)")
            } else {
                ParolaLog.notice(.audioCapture, "file runs back to full speed")
            }
            yield.setCallActive(microphone.inUse)
        }
        scheduleWake()
    }

    /// A flip waits out its settle or its grace, and Core Audio may say nothing more by then.
    private func scheduleWake() {
        wake?.cancel()
        wake = nil
        guard let deadline = microphone.nextDeadline else { return }
        let session = session
        let snapshot = snapshot
        wake = Task { [weak self, readQueue] in
            try? await ContinuousClock().sleep(until: deadline)
            guard !Task.isCancelled else { return }
            readQueue.async {
                let processes = snapshot()
                let at = ContinuousClock.now
                Task { @MainActor in self?.ingest(processes, at: at, session: session) }
            }
        }
    }
}
