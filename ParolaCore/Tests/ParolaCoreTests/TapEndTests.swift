import Foundation
import os
import Testing
@testable import ParolaCore

private actor FakeTap: TargetsGoneReporting {
    var watched: [UInt32]
    var retargetResult: Bool
    private(set) var rewatched: [[UInt32]] = []
    private(set) var retargeted: [[UInt32]] = []
    /// A rebuild under way until it opens, as the reconnect after an audio system restart is.
    private let rebuild: UninterruptibleGate?
    private var rebuilt = false

    init(watched: [UInt32], retargetResult: Bool = false, rebuild: UninterruptibleGate? = nil) {
        self.watched = watched
        self.retargetResult = retargetResult
        self.rebuild = rebuild
    }

    func untilRebuilt() async {
        await rebuild?.wait()
        rebuilt = true
    }

    func watchedProcessObjects() async -> [UInt32] { watched }
    func rewatchTargets(_ survivors: [UInt32], _ handler: @escaping @Sendable () -> Void) async {
        rewatched.append(survivors)
        watched = survivors
    }
    func retarget(to objects: [UInt32]) async -> Bool {
        retargeted.append(objects)
        return retargetResult && (rebuild == nil || rebuilt)
    }
    func whenTargetsGone(_ handler: @escaping @Sendable () -> Void) async {}
    func whenCaptureEnds(_ handler: @escaping @Sendable () -> Void) async {}
    func start() async throws {}
    func prepare() async throws -> URL { throw CancellationError() }
    func cancel() async {}
}

private func probe(_ objects: [UInt32], outputting: Set<UInt32> = []) -> TapEnd.Probe {
    TapEnd.Probe(objects: { objects }, isRunningOutput: { outputting.contains($0) })
}

private func resolved(_ tap: FakeTap, probe: TapEnd.Probe, followed: Awaitable<Int> = Awaitable(0)) async -> TapEnd? {
    let clock = TestClock()
    let task = Task {
        await TapEnd.resolve(tap, after: .seconds(1), on: clock, probe: probe, followed: { followed.increment() }, rearm: {})
    }
    await clock.waitForSleeper()
    clock.advance(by: .seconds(1))
    return await task.value
}

@Suite("TapEnd")
struct TapEndTests {
    @Test("a bundle with no objects left is a quit")
    func quit() {
        #expect(TapEnd.verdict(watched: [1, 2], probe: probe([])) == .ended(.quit))
    }

    @Test("a camera helper leaving while the main process still plays keeps the capture going")
    func helperLeavesMainPlays() {
        #expect(TapEnd.verdict(watched: [1, 2], probe: probe([1], outputting: [1])) == .alive(survivors: [1]))
    }

    @Test("an audio helper that respawns as a new object reads as stopped sending")
    func respawn() {
        #expect(TapEnd.verdict(watched: [1, 2], probe: probe([1, 3])) == .ended(.stoppedSending))
        #expect(TapEnd.verdict(watched: [2], probe: probe([5])) == .ended(.stoppedSending))
    }

    @Test("quiet survivors with nothing new are not an end")
    func quietSurvivors() {
        #expect(TapEnd.verdict(watched: [1, 2], probe: probe([1])) == .alive(survivors: [1]))
    }

    @Test("a playing survivor outranks a new object")
    func playingSurvivorWins() {
        #expect(TapEnd.verdict(watched: [1, 2], probe: probe([1, 3], outputting: [1])) == .alive(survivors: [1]))
    }

    @Test("the re-query runs after the settle, so a family that finishes leaving inside it reads as quit", .timeLimit(.minutes(1)))
    func requeryAfterSettle() async {
        let clock = TestClock()
        let objects = OSAllocatedUnfairLock<[UInt32]>(initialState: [1])
        let probe = TapEnd.Probe(objects: { objects.withLock { $0 } }, isRunningOutput: { _ in false })
        let task = Task { await TapEnd.settled(after: .seconds(1), on: clock, watched: [1, 2], probe: probe) }
        await clock.waitForSleeper()
        objects.withLock { $0 = [] }
        clock.advance(by: .seconds(1))
        #expect(await task.value == .ended(.quit))
    }

    @Test("a helper back inside the settle reads as stopped sending", .timeLimit(.minutes(1)))
    func respawnInsideSettle() async {
        let clock = TestClock()
        let objects = OSAllocatedUnfairLock<[UInt32]>(initialState: [])
        let probe = TapEnd.Probe(objects: { objects.withLock { $0 } }, isRunningOutput: { _ in false })
        let task = Task { await TapEnd.settled(after: .seconds(1), on: clock, watched: [2], probe: probe) }
        await clock.waitForSleeper()
        objects.withLock { $0 = [5] }
        clock.advance(by: .seconds(1))
        #expect(await task.value == .ended(.stoppedSending))
    }

    @Test("a cancel during the settle gives nil", .timeLimit(.minutes(1)))
    func cancelled() async {
        let clock = TestClock()
        let task = Task { await TapEnd.settled(after: .seconds(1), on: clock, watched: [1], probe: probe([1])) }
        await clock.waitForSleeper()
        task.cancel()
        #expect(await task.value == nil)
    }

    @Test("resolve watches a living tap's survivors again and reports no end", .timeLimit(.minutes(1)))
    func resolveRearms() async {
        let clock = TestClock()
        let tap = FakeTap(watched: [1, 2])
        let task = Task {
            await TapEnd.resolve(tap, after: .seconds(1), on: clock, probe: probe([1], outputting: [1]), rearm: {})
        }
        await clock.waitForSleeper()
        clock.advance(by: .seconds(1))
        #expect(await task.value == nil)
        #expect(await tap.rewatched == [[1]])
    }

    @Test("resolve returns a real end without watching again", .timeLimit(.minutes(1)))
    func resolveEnds() async {
        let clock = TestClock()
        let tap = FakeTap(watched: [1, 2])
        let task = Task { await TapEnd.resolve(tap, after: .seconds(1), on: clock, probe: probe([]), rearm: {}) }
        await clock.waitForSleeper()
        clock.advance(by: .seconds(1))
        #expect(await task.value == .quit)
        #expect(await tap.rewatched.isEmpty)
    }

    @Test("a respawn the tap follows is no end, says so once, and every current object is watched", .timeLimit(.minutes(1)))
    func respawnFollowed() async {
        let tap = FakeTap(watched: [1, 2], retargetResult: true)
        let followed = Awaitable(0)
        #expect(await resolved(tap, probe: probe([1, 3]), followed: followed) == nil)
        #expect(await tap.retargeted == [[1, 3]])
        #expect(await tap.rewatched == [[1, 3]])
        #expect(followed.value == 1)
    }

    @Test("a respawn the tap can't follow still reads as stopped sending, and the app is watched for the next one", .timeLimit(.minutes(1)))
    func respawnNotFollowed() async {
        let tap = FakeTap(watched: [2], retargetResult: false)
        let followed = Awaitable(0)
        #expect(await resolved(tap, probe: probe([5]), followed: followed) == .stoppedSending)
        #expect(await tap.retargeted == [[5]])
        #expect(await tap.rewatched == [[5]])
        #expect(followed.value == 0)
    }

    @Test("a playing survivor with a new object beside it is followed too", .timeLimit(.minutes(1)))
    func playingSurvivorFollowed() async {
        let tap = FakeTap(watched: [1, 2], retargetResult: true)
        #expect(await resolved(tap, probe: probe([1, 3], outputting: [1])) == nil)
        #expect(await tap.retargeted == [[1, 3]])
        #expect(await tap.rewatched == [[1, 3]])
    }

    @Test("an app renumbered while its tap is rebuilt, as an audio system restart does, is followed once the rebuild ends, not read as stopped", .timeLimit(.minutes(1)))
    func renumberedDuringARebuildIsFollowed() async throws {
        let rebuild = UninterruptibleGate()
        let tap = FakeTap(watched: [1, 2], retargetResult: true, rebuild: rebuild)
        let followed = Awaitable(0)
        let clock = TestClock()
        let ending = GuardedTask {
            await TapEnd.resolve(tap, after: .seconds(1), on: clock, probe: probe([7, 8]), followed: { followed.increment() }, rearm: {})
        }
        await clock.waitForSleeper()
        clock.advance(by: .seconds(1))
        await rebuild.arrivals.wait(atLeast: 1, "the check to wait for the rebuild")
        #expect(await tap.retargeted.isEmpty, "nothing is judged while the tap is being rebuilt")

        rebuild.open()
        let end = try await ending.value("the check to end")
        #expect(end == .some(nil), "no end")
        #expect(await tap.retargeted == [[7, 8]])
        #expect(followed.value == 1)
    }

    @Test("a quit never asks the tap to retarget", .timeLimit(.minutes(1)))
    func quitDoesNotRetarget() async {
        let tap = FakeTap(watched: [1, 2], retargetResult: true)
        #expect(await resolved(tap, probe: probe([])) == .quit)
        #expect(await tap.retargeted.isEmpty)
        #expect(await tap.rewatched.isEmpty)
    }

    @Test("a tap waiting for the app's first audio process follows it at once, with no settle", .timeLimit(.minutes(1)))
    func waitingTapFollowsFirstArrival() async {
        let tap = FakeTap(watched: [], retargetResult: true)
        let followed = Awaitable(0)
        let end = await TapEnd.resolve(
            tap, after: .seconds(1), on: TestClock(), probe: probe([7]), followed: { followed.increment() }, rearm: {}
        )
        #expect(end == nil)
        #expect(await tap.retargeted == [[7]])
        #expect(await tap.rewatched == [[7]])
        #expect(followed.value == 1)
    }
}
