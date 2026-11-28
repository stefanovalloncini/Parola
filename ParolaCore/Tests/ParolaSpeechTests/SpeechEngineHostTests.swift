import Foundation
import Testing
import os
@testable import ParolaSpeech

@Suite("SpeechEngineHost")
struct SpeechEngineHostTests {
    private final class Log: Sendable {
        private let lines = OSAllocatedUnfairLock<[String]>(initialState: [])
        let changes = Awaitable(0)
        var all: [String] { lines.withLock { $0 } }
        func add(_ line: String) {
            lines.withLock { $0.append(line) }
            changes.increment()
        }
        func count(_ line: String) -> Int { all.filter { $0 == line }.count }
    }

    private struct FakeEngine: ResidentSpeechEngine {
        let name: String
        let log: Log
        func unload() async { log.add("unload \(name)") }
    }

    private func host(_ clock: TestClock = TestClock()) -> SpeechEngineHost {
        SpeechEngineHost(idleTimeout: .seconds(600), clock: clock, watchesMemoryPressure: false)
    }

    private func maker(_ name: String, _ log: Log) -> @Sendable () async throws -> any ResidentSpeechEngine {
        {
            log.add("load \(name)")
            return FakeEngine(name: name, log: log)
        }
    }

    @Test("a second lease for the same pack reuses the loaded engine")
    func reuse() async throws {
        let log = Log()
        let host = host()
        let first = try await host.lease(pack: "a", make: maker("a", log))
        let second = try await host.lease(pack: "a", make: maker("a", log))
        #expect(log.all == ["load a"])
        #expect(await host.leaseCount(of: "a") == 2)
        await host.release(first)
        await host.release(second)
    }

    @Test("an engine nobody leases unloads after 600 seconds, and a lease taken meanwhile keeps it")
    func idleUnload() async throws {
        let log = Log()
        let clock = TestClock()
        let host = host(clock)
        let lease = try await host.lease(pack: "a", make: maker("a", log))
        await host.release(lease)
        await clock.waitForSleeper()

        let again = try await host.lease(pack: "a", make: maker("a", log))
        clock.advance(by: .seconds(600))
        await host.release(again)
        #expect(log.count("unload a") == 0)

        await clock.waitForSleeper()
        clock.advance(by: .seconds(599))
        #expect(log.count("unload a") == 0)
        clock.advance(by: .seconds(1))
        await log.changes.wait(until: { $0 >= 2 }, "the idle unload")
        #expect(log.all == ["load a", "unload a"])
        #expect(await host.residentPack == nil)
    }

    @Test("an eviction waits for a lease taken before the engine finished loading, and lands when it is released")
    func evictWaitsForLease() async throws {
        let log = Log()
        let loading = TestSignal()
        let finish = TestSignal()
        let host = host()
        let held = GuardedTask {
            try await host.lease(pack: "a") {
                loading.fire()
                await finish.wait("the test to finish the load")
                log.add("load a")
                return FakeEngine(name: "a", log: log)
            }
        }
        await loading.wait("the load to start")
        let evicting = GuardedTask { await host.evict("a") }
        for _ in 0..<50 { await Task.yield() }
        finish.fire()
        let lease = try #require(try await held.value("the lease"))
        for _ in 0..<50 { await Task.yield() }
        #expect(!evicting.isFinished)
        log.add("release a")
        await host.release(lease)
        _ = try await evicting.value("the eviction")
        #expect(log.all == ["load a", "release a", "unload a"])
        #expect(await host.residentPack == nil)
    }

    @Test("evicting an engine with no lease unloads it at once")
    func evictIdle() async throws {
        let log = Log()
        let host = host()
        try await host.prewarm(pack: "a", make: maker("a", log))
        await host.evict("a")
        #expect(log.all == ["load a", "unload a"])
        await host.evict("a")
        #expect(log.count("unload a") == 1)
    }

    @Test("memory pressure unloads an engine nobody leases and leaves a leased one")
    func pressure() async throws {
        let log = Log()
        let host = host()
        let lease = try await host.lease(pack: "a", make: maker("a", log))
        await host.simulateMemoryPressure()
        #expect(log.count("unload a") == 0)
        await host.release(lease)
        #expect(log.all == ["load a", "unload a"])
    }

    @Test("a memory warning during a reading waits for its lease, then unloads as the lease is released")
    func pressureWaitsForReading() async throws {
        let log = Log()
        let host = host()
        let reading = try await host.lease(pack: "a", make: maker("a", log))
        let render = try await host.lease(pack: "a", make: maker("a", log))
        await host.simulateMemoryPressure()
        await host.release(render)
        #expect(log.count("unload a") == 0)
        await host.release(reading)
        #expect(log.all == ["load a", "unload a"])
    }

    @Test("switching packs unloads the previous engine before the new one loads")
    func oneResidentEngine() async throws {
        let log = Log()
        let host = host()
        try await host.prewarm(pack: "a", make: maker("a", log))
        let lease = try await host.lease(pack: "b", make: maker("b", log))
        #expect(log.all == ["load a", "unload a", "load b"])
        #expect(await host.residentPack == "b")
        await host.release(lease)
    }

    @Test("a switch waits for the previous pack's last lease")
    func switchWaitsForLease() async throws {
        let log = Log()
        let host = host()
        let held = try await host.lease(pack: "a", make: maker("a", log))
        let switching = GuardedTask { try await host.lease(pack: "b", make: self.maker("b", log)) }
        for _ in 0..<50 { await Task.yield() }
        log.add("release a")
        await host.release(held)
        let lease = try #require(try await switching.value("the switch"))
        #expect(log.all == ["load a", "release a", "unload a", "load b"])
        await host.release(lease)
    }

    @Test("a lease waiting for another pack to drain stops waiting when its task is cancelled, and the other pack carries on")
    func cancelledDrainWait() async throws {
        let log = Log()
        let host = host()
        let held = try await host.lease(pack: "a", make: maker("a", log))
        let waiting = GuardedTask { try await host.lease(pack: "b", make: self.maker("b", log)) }
        var parked = false
        for _ in 0..<10_000 where !parked {
            parked = await host.pendingDrainWaits > 0
            if !parked { await Task.yield() }
        }
        try #require(parked)

        waiting.cancel()
        await #expect(throws: CancellationError.self) { _ = try await waiting.value("the cancelled lease") }
        #expect(await host.pendingDrainWaits == 0)
        #expect(await host.leaseCount(of: "a") == 1)

        await host.release(held)
        await host.evict("a")
        let lease = try await host.lease(pack: "b", make: maker("b", log))
        #expect(log.all == ["load a", "unload a", "load b"])
        await host.release(lease)
    }

    @Test("a lease cancelled before it starts to wait never waits")
    func cancelledBeforeWaiting() async throws {
        let log = Log()
        let host = host()
        let held = try await host.lease(pack: "a", make: maker("a", log))
        let waiting = GuardedTask { try await host.lease(pack: "b", make: self.maker("b", log)) }
        waiting.cancel()

        await #expect(throws: CancellationError.self) { _ = try await waiting.value("the cancelled lease") }
        #expect(await host.pendingDrainWaits == 0)
        await host.release(held)
        #expect(log.all == ["load a"])
    }

    @Test("a load that fails leaves nothing resident, and the next lease tries again")
    func failedLoad() async throws {
        struct Boom: Error {}
        let log = Log()
        let host = host()
        await #expect(throws: Boom.self) { _ = try await host.lease(pack: "a") { throw Boom() } }
        #expect(await host.residentPack == nil)
        let lease = try await host.lease(pack: "a", make: maker("a", log))
        #expect(log.all == ["load a"])
        await host.release(lease)
    }
}
