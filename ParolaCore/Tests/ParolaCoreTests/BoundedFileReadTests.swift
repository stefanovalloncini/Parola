import Foundation
import Testing
@testable import ParolaCore

@Suite("Bounded file reads")
struct BoundedFileReadTests {
    @Test("a read that comes back in time reports its value")
    func fastReadReturnsValue() async {
        let outcome = await BoundedFileRead.run(deadline: .seconds(5), clock: TestClock()) { 42 }
        guard case .done(let value) = outcome else {
            Issue.record("expected a value, got a timeout")
            return
        }
        #expect(value == 42)
    }

    @Test("a read that never returns stops holding the caller at the deadline")
    func parkedReadTimesOut() async throws {
        let clock = TestClock()
        let unblock = DispatchSemaphore(value: 0)
        defer { unblock.signal() }
        let read = GuardedTask {
            await BoundedFileRead.run(deadline: .milliseconds(200), clock: clock) { () -> Int in
                unblock.wait()
                return 1
            }
        }

        await clock.waitForSleeper()
        clock.advance(by: .milliseconds(200))

        let outcome = try await read.value("the caller to get control back while the read is still parked")
        guard case .timedOut? = outcome else {
            Issue.record("expected a timeout, got \(String(describing: outcome))")
            return
        }
    }

    @Test("small files get the header budget and large ones get a proportional one")
    func budgetScalesWithSize() {
        #expect(FileReadDeadline.budget(forBytes: 0) == FileReadDeadline.header)
        #expect(FileReadDeadline.budget(forBytes: 50_000_000) == FileReadDeadline.header)
        #expect(FileReadDeadline.budget(forBytes: 500_000_000) == .seconds(100))
        #expect(FileReadDeadline.budget(forBytes: .max) == FileReadDeadline.ceiling)
    }

    @Test("five hours of 64 kbps audio get time to decode, not only to be read")
    func decodeBudgetScalesWithDuration() {
        let fiveHours: UInt64 = 144_000_000
        #expect(FileReadDeadline.budget(forBytes: fiveHours, durationSeconds: 5 * 3600) == .seconds(360))
        #expect(FileReadDeadline.budget(forBytes: fiveHours, durationSeconds: nil) == FileReadDeadline.header)
    }

    @Test("an unstattable path falls back to the header budget")
    func missingFileGetsHeaderBudget() {
        let url = URL(fileURLWithPath: "/does/not/exist-\(UUID().uuidString)")
        #expect(FileReadDeadline.forReading(url) == FileReadDeadline.header)
    }
}
