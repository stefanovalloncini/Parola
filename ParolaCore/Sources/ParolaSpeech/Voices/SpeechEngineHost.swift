import Foundation
import ParolaCore

/// A loaded neural engine the host can drop to give its memory back.
public protocol ResidentSpeechEngine: Sendable {
    func unload() async
}

/// Keeps at most one neural engine in memory, keyed by pack. A render holds a lease while it uses the engine,
/// and a reading holds one for its whole length; an engine with no lease unloads after `idleTimeout`, and a
/// memory-pressure warning that arrives while it is leased unloads it as the last lease goes. A lease taken before
/// the engine finished loading keeps it alive through an eviction. Its registry is its own, never the
/// transcription engines'.
public actor SpeechEngineHost {
    public struct Lease: Sendable {
        public let pack: String
        public let engine: any ResidentSpeechEngine
        fileprivate let residentID: Int
    }

    private final class Resident {
        let id: Int
        let pack: String
        var engine: (any ResidentSpeechEngine)?
        var loading: Task<any ResidentSpeechEngine, any Error>?
        var leases = 0
        var pressureDeferred = false
        var drainWaiters: [UUID: CheckedContinuation<Void, Never>] = [:]

        init(id: Int, pack: String) {
            self.id = id
            self.pack = pack
        }
    }

    private let idleTimeout: Duration
    private let clock: any Clock<Duration>
    private let watchesMemoryPressure: Bool
    private var resident: Resident?
    private var lastID = 0
    private var idleUnload = IdleUnloadTimer()
    private var unloadTail: Task<Void, Never>?
    private var pressureSource: (any DispatchSourceMemoryPressure)?

    public init(
        idleTimeout: Duration? = nil,
        clock: any Clock<Duration> = ContinuousClock(),
        watchesMemoryPressure: Bool = true
    ) {
        self.idleTimeout = idleTimeout ?? ModelResidency.idleTimeout
        self.clock = clock
        self.watchesMemoryPressure = watchesMemoryPressure
    }

    public var residentPack: String? { resident?.pack }

    package var pendingDrainWaits: Int { resident?.drainWaiters.count ?? 0 }

    public func leaseCount(of pack: String) -> Int {
        resident?.pack == pack ? resident?.leases ?? 0 : 0
    }

    /// Takes the engine for `pack`, building it with `make` when it isn't loaded. The lease is counted before
    /// anything is awaited, so an eviction or an idle fire that lands during the load can't unload it. A task
    /// cancelled while it waits for another pack to drain throws `CancellationError` and holds nothing.
    public func lease(
        pack: String,
        make: @escaping @Sendable () async throws -> any ResidentSpeechEngine
    ) async throws -> Lease {
        installPressureSourceIfNeeded()
        idleUnload.disarm()
        while let current = resident, current.pack != pack {
            try Task.checkCancellation()
            guard current.leases == 0 else {
                try await waitForDrain(of: current)
                continue
            }
            await unloadNow(current)
        }
        let target: Resident
        if let existing = resident, existing.pack == pack {
            target = existing
        } else {
            lastID += 1
            target = Resident(id: lastID, pack: pack)
            let tail = unloadTail
            target.loading = Task {
                await tail?.value
                return try await make()
            }
            resident = target
        }
        target.leases += 1
        let lease: Lease
        do {
            lease = Lease(pack: pack, engine: try await engine(of: target), residentID: target.id)
        } catch {
            target.leases -= 1
            if resident === target, target.engine == nil {
                resident = nil
                resumeWaiters(of: target)
            }
            throw error
        }
        return lease
    }

    public func release(_ lease: Lease) async {
        guard let current = resident, current.id == lease.residentID, current.leases > 0 else { return }
        current.leases -= 1
        guard current.leases == 0 else { return }
        resumeWaiters(of: current)
        if current.pressureDeferred {
            await unloadNow(current)
        } else {
            armIdleUnload(current)
        }
    }

    /// Loads the engine and holds it for the idle timeout, so the first read doesn't pay the compile.
    public func prewarm(
        pack: String,
        make: @escaping @Sendable () async throws -> any ResidentSpeechEngine
    ) async throws {
        let lease = try await lease(pack: pack, make: make)
        await release(lease)
    }

    /// Returns once `pack` is unloaded, waiting for its leases to be released first.
    public func evict(_ pack: String) async {
        while let current = resident, current.pack == pack {
            if current.leases > 0 {
                await withCheckedContinuation { current.drainWaiters[UUID()] = $0 }
            } else {
                await unloadNow(current)
            }
        }
    }

    /// Tests stand in for the event the dispatch source delivers.
    package func simulateMemoryPressure() async {
        await unloadUnderPressure()
    }

    // MARK: - Unloading

    private func engine(of resident: Resident) async throws -> any ResidentSpeechEngine {
        if let engine = resident.engine { return engine }
        guard let loading = resident.loading else { throw CancellationError() }
        let engine = try await loading.value
        resident.engine = engine
        resident.loading = nil
        return engine
    }

    private func unloadNow(_ target: Resident) async {
        guard resident === target else { return }
        resident = nil
        idleUnload.disarm()
        resumeWaiters(of: target)
        let previous = unloadTail
        let engine = target.engine
        let loading = target.loading
        let task = Task {
            await previous?.value
            if let engine {
                await engine.unload()
            } else if let loaded = try? await loading?.value {
                await loaded.unload()
            }
        }
        unloadTail = task
        await task.value
        if let kind = VoiceCatalog.pack(id: target.pack)?.engine {
            ParolaLog.info(.readAloud, "speech engine unloaded", [.engine: .safe(kind)])
        }
    }

    private func waitForDrain(of target: Resident) async throws {
        let id = UUID()
        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                if Task.isCancelled {
                    continuation.resume()
                } else {
                    target.drainWaiters[id] = continuation
                }
            }
        } onCancel: {
            Task { await self.cancelDrainWait(id) }
        }
        try Task.checkCancellation()
    }

    private func cancelDrainWait(_ id: UUID) {
        resident?.drainWaiters.removeValue(forKey: id)?.resume()
    }

    private func resumeWaiters(of target: Resident) {
        let waiters = target.drainWaiters
        target.drainWaiters = [:]
        for waiter in waiters.values { waiter.resume() }
    }

    private func armIdleUnload(_ target: Resident) {
        let id = target.id
        idleUnload.arm(after: idleTimeout, clock: clock) { [weak self] epoch in
            await self?.unloadAfterIdle(id: id, epoch: epoch)
        }
    }

    private func unloadAfterIdle(id: Int, epoch: Int) async {
        guard idleUnload.isCurrent(epoch), let current = resident, current.id == id, current.leases == 0 else { return }
        await unloadNow(current)
    }

    private func unloadUnderPressure() async {
        guard let current = resident else { return }
        guard current.leases == 0 else {
            current.pressureDeferred = true
            return
        }
        await unloadNow(current)
    }

    private func installPressureSourceIfNeeded() {
        guard watchesMemoryPressure, pressureSource == nil else { return }
        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .global())
        source.setEventHandler { [weak self] in
            guard let self else { return }
            Task { await self.unloadUnderPressure() }
        }
        source.activate()
        pressureSource = source
    }
}
