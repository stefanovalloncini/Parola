import Foundation
@testable import ParolaCore
import ParolaTestSupport
import Testing

@Suite("The date things are deleted by")
struct ClockTrustTests {
    private let start = Date(timeIntervalSince1970: 1_798_000_000)

    private func day(_ days: Double) -> Date {
        start.addingTimeInterval(days * 86_400)
    }

    /// A Mac in daily use, up to `day(0)`.
    private func inUse() -> ClockTrust {
        var trust = ClockTrust()
        for past in stride(from: -6.0, through: 0, by: 1) { _ = trust.look(at: day(past)) }
        return trust
    }

    @Test("in daily use, a weekend included, today's date counts")
    func dailyUse() {
        var trust = inUse()
        #expect(trust.trusted == day(0))
        #expect(trust.look(at: day(0.1)) == day(0.1))
        #expect(trust.look(at: day(2.9)) == day(2.9))
    }

    @Test("the first look of all deletes nothing, and the third day does")
    func firstLook() {
        var trust = ClockTrust()
        #expect(trust.look(at: day(0)) == .distantPast)
        #expect(trust.look(at: day(2)) == .distantPast)
        #expect(trust.look(at: day(3)) == day(3))
    }

    @Test("a clock a year ahead counts for nothing while it is new, and putting it right leaves no trace")
    func aYearAhead() {
        var trust = inUse()
        #expect(trust.look(at: day(365)) == day(0))
        #expect(trust.look(at: day(366)) == day(0))
        #expect(trust.look(at: day(1)) == day(0))
        #expect(trust.look(at: day(1.1)) == day(1.1))
    }

    @Test("one put right only in part, or by a minute, is still in doubt")
    func stillAhead() {
        var trust = inUse()
        _ = trust.look(at: day(365))
        #expect(trust.look(at: day(364.9)) == day(0))
        #expect(trust.look(at: day(366)) == day(0))
        #expect(trust.look(at: day(200)) == day(0))
        #expect(trust.look(at: day(202)) == day(0))
    }

    @Test("after three weeks away the new date counts on the third day")
    func holiday() {
        var trust = inUse()
        #expect(trust.look(at: day(21)) == day(0))
        #expect(trust.look(at: day(23)) == day(0))
        #expect(trust.look(at: day(24)) == day(24))
    }

    @Test("opened once a month, Parola goes by the visit before")
    func onceAMonth() {
        var trust = inUse()
        #expect(trust.look(at: day(30)) == day(0))
        #expect(trust.look(at: day(60)) == day(30))
        #expect(trust.look(at: day(425)) == day(60))
    }

    @Test("a clock that went back takes the date with it, and its way forward again has to stand")
    func setBack() {
        var trust = inUse()
        #expect(trust.look(at: day(-9_000)) == day(-9_000))
        #expect(trust.look(at: day(1)) == day(-9_000))
        #expect(trust.look(at: day(4)) == day(4))
    }

    @MainActor
    @Test("the look is kept from one launch to the next")
    func keptInDefaults() {
        let defaults = temporaryDefaults()
        #expect(ClockTrust.date(at: day(0), in: defaults) == .distantPast)
        #expect(ClockTrust.date(at: day(3), in: defaults) == day(3))
        #expect(ClockTrust.date(at: day(368), in: defaults) == day(3))
    }
}
