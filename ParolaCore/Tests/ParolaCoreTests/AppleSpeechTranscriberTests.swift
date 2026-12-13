import Foundation
import os
import Testing
@testable import ParolaCore

@Suite("Apple Speech transcriber")
struct AppleSpeechTranscriberTests {
    @Test("Apple Speech says it can time words")
    func timesWords() {
        #expect(EngineCapabilities.appleSpeechDefaults.supportsWordTimestamps)
    }

    @Test("pickLocale honors an explicit language code")
    func pickLocaleExplicit() {
        let locale = AppleSpeechTranscriber.pickLocale(language: "it")
        #expect(locale.identifier.starts(with: "it"))
    }

    @Test("pickLocale falls back to current when language is nil")
    func pickLocaleNilFallback() {
        let locale = AppleSpeechTranscriber.pickLocale(language: nil)
        #expect(locale.identifier.isEmpty == false)
    }

    @Test("pickLocale uses a bare-language locale when no region default exists")
    func pickLocaleNoRegionDefault() {
        // Swedish has no entry in regionDefaults; it must not fabricate an invalid "sv_US".
        let sv = AppleSpeechTranscriber.pickLocale(language: "sv")
        #expect(sv.identifier == "sv")
        #expect(sv.identifier.contains("US") == false)
        // Languages with a known region default still get it.
        #expect(AppleSpeechTranscriber.pickLocale(language: "en").identifier == "en_US")
        #expect(AppleSpeechTranscriber.pickLocale(language: "it").identifier == "it_IT")
    }

    @Test("synthetic model id is stable")
    func syntheticIDStable() {
        #expect(AppleSpeechTranscriber.syntheticModelID == "apple-speech-analyzer")
    }

    @Test("the collector's callback interval is a tenth of a second")
    func callbackIntervalIsATenthOfASecond() {
        #expect(AppleSpeechTranscriber.callbackInterval == .milliseconds(100))
    }

    @Test("ModelCatalog exposes apple speech variant on macOS 26+")
    func catalogExposesVariant() {
        guard #available(macOS 26.0, iOS 26.0, *) else { return }
        let entry = ModelCatalog.variant(id: AppleSpeechTranscriber.syntheticModelID)
        #expect(entry != nil)
        #expect(entry?.engineID == .appleSpeech)
        #expect(entry?.sizeBytes == 0)
    }

    @Test("ModelStore reports apple speech as installed without disk presence")
    func storeReportsInstalled() {
        guard #available(macOS 26.0, iOS 26.0, *) else { return }
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("parola-test-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let store = ModelStore(modelsDirectory: tmp)
        #expect(store.isInstalled(AppleSpeechTranscriber.syntheticModelID))
    }

    @Test("an unreported tail is measured from the last result, not from the last segment kept")
    func unreportedTailMeasuresTheGap() throws {
        let gap = try #require(AppleSpeechTranscriber.unreportedTail(duration: 650.07, lastResultEnd: 607.02))
        #expect(abs(gap - 43.05) < 0.001)
        #expect(AppleSpeechTranscriber.unreportedTail(duration: 951.04, lastResultEnd: 951.0) == nil)
        #expect(AppleSpeechTranscriber.unreportedTail(duration: 20, lastResultEnd: nil) == 20)
        #expect(AppleSpeechTranscriber.unreportedTail(duration: 10, lastResultEnd: nil) == nil)
        #expect(AppleSpeechTranscriber.unreportedTail(duration: 0, lastResultEnd: nil) == nil)
    }

    @Test("cancelInFlight without a running transcribe is a no-op")
    func cancelInFlightIdle() async {
        guard #available(macOS 26.0, iOS 26.0, *) else { return }
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("parola-test-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let store = ModelStore(modelsDirectory: tmp)
        let engine = AppleSpeechTranscriber(modelStore: store)
        await engine.cancelInFlight()
        let loaded = await engine.loadedModelName()
        #expect(loaded == nil)
    }

    @Test("a run whose analyzers were cancelled reports it instead of returning what was analyzed")
    func cancelledRunThrows() async throws {
        guard #available(macOS 26.0, iOS 26.0, *) else { return }
        let cancellation = AnalyzerCancellation()
        try await cancellation.throwIfCancelled()
        await cancellation.cancel()
        await #expect(throws: CancellationError.self) { try await cancellation.throwIfCancelled() }
    }

    @Test("a run starting while a stop is in flight waits for it and then for the settle")
    func gateHoldsNewRunsUntilSettled() async {
        let idleClock = ManualClock()
        let idleGate = SettleGate(duration: .seconds(30), clock: idleClock.timekeeper)
        await idleGate.waitUntilSettled()
        #expect(idleClock.elapsed == .zero)

        let clock = ManualClock()
        let gate = SettleGate(duration: .milliseconds(150), clock: clock.timekeeper)

        gate.beginStop()
        let ender = Task {
            try? await clock.timekeeper.sleep(.milliseconds(100))
            gate.endStop()
        }
        let waiter = Task { await gate.waitUntilSettled() }
        await clock.run(until: waiter)
        await ender.value
        #expect(clock.elapsed >= .milliseconds(250))
    }

    @Test("a cancelled caller still waits out the settle")
    func gateWaitSurvivesCancellation() async {
        let clock = ManualClock()
        let gate = SettleGate(duration: .milliseconds(100), clock: clock.timekeeper)
        gate.beginStop()
        gate.endStop()
        let waiter = Task { await gate.waitUntilSettled() }
        waiter.cancel()
        await clock.run(until: waiter)
        #expect(clock.elapsed >= .milliseconds(100))
    }

    @Test("a stop that never returns holds new runs only up to the limit")
    func gateGivesUpOnAHungStop() async {
        let clock = ManualClock()
        let gate = SettleGate(duration: .milliseconds(100), clock: clock.timekeeper)
        gate.beginStop()
        let waiter = Task { await gate.waitUntilSettled(limit: .milliseconds(200)) }
        await clock.run(until: waiter)
        #expect(clock.elapsed >= .milliseconds(200))
        #expect(clock.elapsed < .seconds(1))
    }
}

private final class ManualClock: Sendable {
    private struct State {
        var elapsed = Duration.zero
        var sleepers: [(wake: Duration, continuation: CheckedContinuation<Void, Never>)] = []
    }

    private let origin = ContinuousClock.now
    private let state = OSAllocatedUnfairLock(initialState: State())

    var elapsed: Duration { state.withLock { $0.elapsed } }

    var timekeeper: SettleGate.Timekeeper {
        SettleGate.Timekeeper(
            now: { [self] in origin + elapsed },
            sleep: { [self] duration in
                await withCheckedContinuation { continuation in
                    let ready = state.withLock { state -> Bool in
                        let wake = state.elapsed + duration
                        guard wake > state.elapsed else { return true }
                        state.sleepers.append((wake, continuation))
                        return false
                    }
                    if ready { continuation.resume() }
                }
            })
    }

    func run(until task: Task<Void, Never>) async {
        let finished = OSAllocatedUnfairLock(initialState: false)
        let watcher = Task {
            await task.value
            finished.withLock { $0 = true }
        }
        while !finished.withLock({ $0 }) {
            advanceToNextSleeper()
            await Task.yield()
        }
        await watcher.value
    }

    private func advanceToNextSleeper() {
        let due = state.withLock { state -> [CheckedContinuation<Void, Never>] in
            guard let next = state.sleepers.map(\.wake).min() else { return [] }
            state.elapsed = max(state.elapsed, next)
            let due = state.sleepers.filter { $0.wake <= state.elapsed }.map(\.continuation)
            state.sleepers.removeAll { $0.wake <= state.elapsed }
            return due
        }
        for continuation in due { continuation.resume() }
    }
}
