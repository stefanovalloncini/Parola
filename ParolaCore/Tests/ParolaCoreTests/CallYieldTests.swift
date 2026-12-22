import Foundation
import Testing
import os
@testable import ParolaCore

@Suite("Call yield")
struct CallYieldTests {
    private struct Turn: Sendable, Equatable {
        var range: Range<Int>
        var priority: TaskPriority
    }

    private func pace(_ yield: CallYield, count: Int, size: Int, opening: Int? = nil, onTurn: @escaping @Sendable (Int) -> Void = { _ in }) async -> [Turn] {
        let turns = OSAllocatedUnfairLock(initialState: [Turn]())
        let results = await yield.paced(count: count, size: size, opening: opening) { range in
            let index = turns.withLock { turns in
                turns.append(Turn(range: range, priority: Task.currentPriority))
                return turns.count - 1
            }
            onTurn(index)
            return Array(range)
        }
        #expect(results == Array(0..<count), "every item once, in order")
        return turns.withLock { $0 }
    }

    @Test("with no call a run decodes in turns of its options' size, at its own priority")
    func noCallKeepsTheRunAsItIs() async {
        let turns = await Task(priority: .userInitiated) {
            await pace(CallYield(), count: 40, size: 16)
        }.value
        #expect(turns.map(\.range) == [0..<16, 16..<32, 32..<40])
        #expect(turns.allSatisfy { $0.priority == .userInitiated })
    }

    @Test("a watched run opens with a small turn and doubles it up to its options' size")
    func watchedRunOpensSmall() async {
        let turns = await pace(CallYield(), count: 40, size: 16, opening: 2)
        #expect(turns.map(\.range) == [0..<2, 2..<6, 6..<14, 14..<30, 30..<40])
        #expect(await pace(CallYield(), count: 5, size: 1, opening: 2).map(\.range.count) == [1, 1, 1, 1, 1])
    }

    @Test("on a call each turn takes two chunks at background priority, though the run waits at user-initiated")
    func callSlowsEveryTurn() async {
        let yield = CallYield()
        yield.setCallActive(true)
        let turns = await Task(priority: .userInitiated) {
            await pace(yield, count: 5, size: 16)
        }.value
        #expect(turns.map(\.range) == [0..<2, 2..<4, 4..<5])
        #expect(turns.allSatisfy { $0.priority == CallYield.callPriority })
    }

    @Test("a call that starts or ends mid-run changes the turns after it")
    func callIsReadBeforeEveryTurn() async {
        let yield = CallYield()
        let started = await pace(yield, count: 40, size: 16) { index in
            if index == 0 { yield.setCallActive(true) }
        }
        #expect(started.map(\.range) == [0..<16, 16..<18, 18..<20] + stride(from: 20, to: 40, by: 2).map { $0..<($0 + 2) })
        let ended = await pace(yield, count: 20, size: 16) { index in
            if index == 1 { yield.setCallActive(false) }
        }
        #expect(ended.map(\.range) == [0..<2, 2..<4, 4..<20])
    }

    @Test("a slowed turn hears the run's language pins")
    func slowedTurnKeepsTaskLocals() async {
        let yield = CallYield()
        yield.setCallActive(true)
        let heard = await LanguageHearingKit.$kept.withValue("it") {
            await yield.paced(count: 1, size: 16) { _ in [LanguageHearingKit.kept] }
        }
        #expect(heard == ["it"])
    }

    @Test("cancelling the run cancels the slowed turn it waits on")
    func cancelReachesSlowedTurn() async {
        let yield = CallYield()
        yield.setCallActive(true)
        let entered = AsyncStream<Void>.makeStream()
        let run = Task {
            await yield.paced(count: 1, size: 16) { _ -> [Bool] in
                entered.continuation.yield()
                while !Task.isCancelled { try? await Task.sleep(for: .milliseconds(5)) }
                return [Task.isCancelled]
            }
        }
        for await _ in entered.stream { break }
        run.cancel()
        #expect(await run.value == [true])
    }

    @Test("runs are counted while they decode, and the observer hears each change once")
    func duringCountsRuns() async {
        let yield = CallYield()
        let heard = OSAllocatedUnfairLock(initialState: [CallYield.State]())
        yield.observe { heard.withLock { $0.append(yield.current) } }
        yield.setCallActive(true)
        yield.setCallActive(true)
        let inside = await yield.during { yield.current }
        #expect(inside == CallYield.State(callActive: true, runs: 1))
        #expect(inside.slowsRuns)
        #expect(!yield.current.slowsRuns, "no run decodes now")
        #expect(heard.withLock { $0 } == [
            CallYield.State(callActive: true, runs: 0),
            CallYield.State(callActive: true, runs: 1),
            CallYield.State(callActive: true, runs: 0),
        ])
    }

    #if os(macOS)
    private static let own: Int32 = 100

    private func slows(_ processes: [AudioProcessInfo], for seconds: Int = 30) -> Bool {
        var mic = SharedMicrophone()
        let t0 = ContinuousClock.now
        let call = !CallActivity.callers(in: processes, ownPID: Self.own).isEmpty
        _ = mic.update(othersInCall: call, at: t0)
        _ = mic.update(othersInCall: call, at: t0.advanced(by: .seconds(seconds)))
        return mic.inUse
    }

    @Test("a system service that keeps input running and plays nothing never slows a run")
    func listeningServiceIsNoCall() {
        let nowPlaying = AudioProcessInfo(
            pid: 1396, bundleID: "com.apple.MediaRemoteUIService", runsInput: true, runsOutput: false, responsiblePID: 1396
        )
        let browser = AudioProcessInfo(pid: 2633, bundleID: "org.mozilla.firefox", runsInput: false, runsOutput: true, responsiblePID: 2633)
        #expect(!slows([nowPlaying, browser], for: 3600))
    }

    @Test("an app that records and plays for 3 s slows a run; for 2 s it doesn't")
    func recordingAndPlayingIsACall() {
        let zoom = AudioProcessInfo(pid: 300, bundleID: "us.zoom.xos", runsInput: true, runsOutput: true, responsiblePID: 300)
        #expect(slows([zoom], for: 3))
        #expect(!slows([zoom], for: 2))
    }

    @Test("an app or a browser tab that only records is no call, nor input in one app and sound in another")
    func recordingAloneIsNoCall() {
        let dictation = AudioProcessInfo(pid: 400, bundleID: "org.example.Dictation", runsInput: true, runsOutput: false, responsiblePID: 400)
        let tab = AudioProcessInfo(pid: 401, bundleID: "com.google.Chrome.helper", runsInput: true, runsOutput: false, responsiblePID: 402)
        let music = AudioProcessInfo(pid: 403, bundleID: "com.apple.Music", runsInput: false, runsOutput: true, responsiblePID: 403)
        #expect(!slows([dictation]))
        #expect(!slows([tab]))
        #expect(!slows([dictation, music]))
    }

    @Test("one app's helpers that record and play make a call")
    func helpersOfOneAppMakeACall() {
        let input = AudioProcessInfo(pid: 401, bundleID: "com.google.Chrome.helper", runsInput: true, runsOutput: false, responsiblePID: 402)
        let output = AudioProcessInfo(pid: 404, bundleID: "com.google.Chrome.helper", runsInput: false, runsOutput: true, responsiblePID: 402)
        #expect(slows([input, output]))
    }

    @Test("FaceTime's daemon records and plays in one process, named or not")
    func faceTimeIsACall() {
        let daemon = AudioProcessInfo(pid: 955, bundleID: "com.apple.avconferenced", runsInput: true, runsOutput: true, responsiblePID: 955)
        #expect(slows([daemon]))
        let nameless = AudioProcessInfo(pid: 956, bundleID: nil, runsInput: true, runsOutput: true)
        #expect(slows([nameless]))
    }

    @Test("a call is named after the app responsible for it when Core Audio lists that app, else after the process that records")
    func callerNames() {
        let input = AudioProcessInfo(pid: 401, bundleID: "com.google.Chrome.helper", runsInput: true, runsOutput: false, responsiblePID: 402)
        let output = AudioProcessInfo(pid: 404, bundleID: "com.google.Chrome.helper.audio", runsInput: false, runsOutput: true, responsiblePID: 402)
        let browser = AudioProcessInfo(pid: 402, bundleID: "com.google.Chrome", runsInput: false, runsOutput: false)
        #expect(CallActivity.callers(in: [input, output, browser], ownPID: Self.own) == [CallActivity.Caller(pid: 402, bundleID: "com.google.Chrome")])
        #expect(CallActivity.callers(in: [output, input], ownPID: Self.own) == [CallActivity.Caller(pid: 402, bundleID: "com.google.Chrome.helper")])
    }

    @Test("Parola's own recording and playing never slow a run, beside another app's sound")
    func ownAudioIsNoCall() {
        let parola = AudioProcessInfo(pid: Self.own, bundleID: "app.parola.ParolaApp", runsInput: true, runsOutput: true)
        let helper = AudioProcessInfo(pid: 101, bundleID: nil, runsInput: true, runsOutput: false, responsiblePID: Self.own)
        let music = AudioProcessInfo(pid: 102, bundleID: "com.apple.Music", runsInput: false, runsOutput: true)
        #expect(!slows([parola, helper, music]))
    }

    @Test("another app's call counts after 3 s and stops counting 10 s after it ends; a blip either way changes nothing")
    func sharedMicrophoneSettles() {
        var mic = SharedMicrophone()
        let t0 = ContinuousClock.now
        func flips(_ othersInCall: Bool, at seconds: Int) -> Bool {
            mic.update(othersInCall: othersInCall, at: t0.advanced(by: .seconds(seconds)))
        }
        #expect(!flips(true, at: 0))
        #expect(mic.nextDeadline == t0.advanced(by: .seconds(3)))
        #expect(!flips(false, at: 1))
        #expect(mic.nextDeadline == nil, "a blip under the settle is forgotten")
        #expect(!flips(true, at: 2))
        #expect(!flips(true, at: 4))
        #expect(flips(true, at: 5))
        #expect(mic.inUse)
        #expect(!flips(false, at: 6))
        #expect(mic.nextDeadline == t0.advanced(by: .seconds(16)))
        #expect(!flips(true, at: 9), "a muted moment keeps the call")
        #expect(!flips(false, at: 10))
        #expect(flips(false, at: 20))
        #expect(!mic.inUse)
    }
    #endif
}
