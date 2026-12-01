import Foundation
import Testing
@testable import ParolaCore

@Suite("Timecode")
struct TimecodeTests {
    @Test("MM:SS under an hour")
    func underAnHour() {
        #expect(Timecode.format(0) == "00:00")
        #expect(Timecode.format(5) == "00:05")
        #expect(Timecode.format(65) == "01:05")
        #expect(Timecode.format(3599) == "59:59")
    }

    @Test("H:MM:SS over an hour")
    func overAnHour() {
        #expect(Timecode.format(3600) == "1:00:00")
        #expect(Timecode.format(3665) == "1:01:05")
        let twoHFiveMSeven = 2 * 3600 + 5 * 60 + 7
        #expect(Timecode.format(Double(twoHFiveMSeven)) == "2:05:07")
    }

    @Test("truncates fractional seconds toward the second a position falls in")
    func truncatesFractionalSeconds() {
        #expect(Timecode.format(22.8) == "00:22")
        #expect(Timecode.format(14.9) == "00:14")
        #expect(Timecode.format(3605.5) == "1:00:05")
    }

    @Test("saturates instead of trapping past Int range")
    func saturatesOnOverflow() {
        let huge = Timecode.format(1e19)
        #expect(huge.filter { $0 == ":" }.count == 2)
        #expect(!huge.isEmpty)
        #expect(Timecode.format(.infinity).filter { $0 == ":" }.count == 2)
    }

    @Test("clamps non-finite and negative input to zero")
    func clampsNonFiniteAndNegative() {
        #expect(Timecode.format(.nan) == "00:00")
        #expect(Timecode.format(-5) == "00:00")
    }

    @Test("parse returns nil instead of trapping when a field overflows Int")
    func parseOverflows() {
        #expect(Timecode.parse("200000000000000000:0") == nil)
        #expect(Timecode.parse("9000000000000000000:0:0") == nil)
    }

    @Test("parse still accepts a large in-range timecode")
    func parseLargeInRange() {
        #expect(Timecode.parse("1000:00:00") == 3_600_000)
    }

    @Test("milliseconds follow the seconds, rounded to the nearest one, under and over an hour")
    func milliseconds() {
        #expect(Timecode.format(65.4321, milliseconds: true) == "01:05.432")
        #expect(Timecode.format(0, milliseconds: true) == "00:00.000")
        #expect(Timecode.format(3665.0999, milliseconds: true) == "1:01:05.100")
        #expect(Timecode.format(59.9996, milliseconds: true) == "01:00.000")
        #expect(Timecode.format(1.15, milliseconds: true) == "00:01.150")
        #expect(Timecode.format(10.01, milliseconds: true) == "00:10.010")
        #expect(Timecode.format(Double(Float(12.34)), milliseconds: true) == "00:12.340")
        #expect(Timecode.format(65.4321, milliseconds: false) == "01:05")
    }
}
