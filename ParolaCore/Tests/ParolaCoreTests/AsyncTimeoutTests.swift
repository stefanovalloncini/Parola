import Foundation
import Testing
import os
@testable import ParolaCore

@Suite("Async timeout race")
struct AsyncTimeoutTests {
    @Test("returns the value when work beats the deadline")
    func workWins() async {
        let value = await AsyncTimeout.run(.seconds(5)) { "fast" }
        #expect(value == "fast")
    }

    @Test("abandons work that ignores cancellation at the deadline")
    func timeoutWinsOverUncancellableWork() async {
        let clock = TestClock()
        let workFinished = OSAllocatedUnfairLock(initialState: false)
        async let raced = AsyncTimeout.run(.milliseconds(50), clock: clock) { () -> String in
            await withCheckedContinuation { continuation in
                DispatchQueue.global().asyncAfter(deadline: .now() + 5) {
                    continuation.resume(returning: ())
                }
            }
            workFinished.withLock { $0 = true }
            return "late"
        }

        await clock.waitForSleeper()
        clock.advance(by: .milliseconds(50))

        #expect(await raced == nil)
        #expect(
            workFinished.withLock { $0 } == false,
            "the caller must get control back at the deadline, not when the work returns"
        )
    }

    @Test("work that wins leaves nothing asleep on the clock")
    func workWinCancelsTheTimer() async throws {
        let clock = TestClock()
        let gate = UninterruptibleGate()
        let raced = GuardedTask {
            await AsyncTimeout.run(.seconds(3600), clock: clock) { () -> String in
                await gate.wait()
                return "done"
            }
        }
        await clock.waitForSleeper()
        gate.open()

        #expect(try await raced.value("the work to win") == "done")
        await clock.waitForNoSleepers("the deadline's timer to stop once the work won")
    }

    @Test("a cancel of the caller reaches the work")
    func callerCancelReachesTheWork() async throws {
        let clock = TestClock()
        let workClock = TestClock()
        let raced = GuardedTask {
            await AsyncTimeout.run(.seconds(3600), clock: clock) { () -> String in
                let slept = (try? await workClock.sleep(for: .seconds(3600), tolerance: nil)) != nil
                return slept ? "slept" : "cancelled"
            }
        }
        await workClock.waitForSleeper()
        await clock.waitForSleeper()
        raced.cancel()

        #expect(try await raced.value("the cancelled caller's wait to end") == "cancelled")
        await clock.waitForNoSleepers("the deadline's timer to stop once the cancelled work returned")
    }

    @Test("cancellable work is cancelled at the deadline")
    func timeoutCancelsResponsiveWork() async {
        let value = await AsyncTimeout.run(.milliseconds(50)) { () -> String in
            try? await Task.sleep(for: .seconds(30))
            return Task.isCancelled ? "cancelled" : "slept"
        }
        #expect(value == nil)
    }
}
