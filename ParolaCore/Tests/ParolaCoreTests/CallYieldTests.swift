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

    private func pace(_ yield: CallYield, count: Int, size: Int, onTurn: @escaping @Sendable (Int) -> Void = { _ in }) async -> [Turn] {
        let turns = OSAllocatedUnfairLock(initialState: [Turn]())
        let results = await yield.paced(count: count, size: size) { range in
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
    @Test("another process recording counts; Parola's own and its helpers' don't, nor one that only plays")
    func othersRecord() {
        let own: Int32 = 100
        let parola = AudioProcessInfo(pid: own, bundleID: "app.parola.ParolaApp", runsInput: true, runsOutput: true)
        let helper = AudioProcessInfo(pid: 101, bundleID: nil, runsInput: true, runsOutput: false, responsiblePID: own)
        let player = AudioProcessInfo(pid: 102, bundleID: "com.apple.Music", runsInput: false, runsOutput: true)
        let daemon = AudioProcessInfo(pid: 103, bundleID: nil, runsInput: true, runsOutput: true, responsiblePID: 103)
        #expect(!CallActivity.othersRecord([parola, helper, player], ownPID: own))
        #expect(CallActivity.othersRecord([parola, daemon], ownPID: own), "FaceTime's daemon names no app")
    }

    @Test("the microphone is shared after 3 s held and stops being after 10 s let go; a blip either way changes nothing")
    func sharedMicrophoneSettles() {
        var mic = SharedMicrophone()
        let t0 = ContinuousClock.now
        func flips(_ othersRecord: Bool, at seconds: Int) -> Bool {
            mic.update(othersRecord: othersRecord, at: t0.advanced(by: .seconds(seconds)))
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
