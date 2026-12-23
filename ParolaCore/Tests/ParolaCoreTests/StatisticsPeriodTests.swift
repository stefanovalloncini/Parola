import Foundation
import Testing
@testable import ParolaCore

@Suite("Statistics period")
struct StatisticsPeriodTests {
    typealias Period = LibraryStatistics.Period

    private func gregorian(firstWeekday: Int = 2, zone: String = "Europe/Rome") throws -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: zone))
        calendar.firstWeekday = firstWeekday
        return calendar
    }

    private func date(_ calendar: Calendar, _ year: Int, _ month: Int, _ day: Int, _ hour: Int = 0, _ minute: Int = 0) throws -> Date {
        try #require(calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute)))
    }

    private func entry(_ id: String, at date: Date, audio: Double = 600) -> LibraryEntry {
        let manifest = ParolaDocument.Manifest(
            createdAt: date, originalAudioName: "\(id).wav", modelName: "whisper", language: "en", durationSeconds: audio
        )
        return LibraryEntry(id: id, bundleURL: URL(fileURLWithPath: "/tmp/\(id).parola"), manifest: manifest)
    }

    @Test("the week starts on the calendar's own first day")
    func weekFollowsTheCalendar() throws {
        let monday = try gregorian(firstWeekday: 2)
        let sunday = try gregorian(firstWeekday: 1)
        // Wednesday 23 December 2026; the 20th is a Sunday.
        let now = try date(monday, 2026, 12, 23, 10)
        let entries = [
            entry("saturday", at: try date(monday, 2026, 12, 19, 12)),
            entry("sunday", at: try date(monday, 2026, 12, 20, 12)),
            entry("monday", at: try date(monday, 2026, 12, 21, 12)),
        ]

        #expect(Period.week.entries(in: entries, now: now, calendar: monday).map(\.id) == ["monday"])
        #expect(Period.week.entries(in: entries, now: now, calendar: sunday).map(\.id) == ["sunday", "monday"])

        let days = LibraryStatistics.Activity.compute(entries: entries, period: .week, now: now, calendar: sunday).buckets
        #expect(days.count == 7)
        #expect(days.map(\.entries) == [1, 1, 0, 0, 0, 0, 0])
    }

    @Test("a recording that ran past midnight counts whole, once, in the period it was saved in", arguments: [
        Period.week, .month, .year,
    ])
    func acrossMidnight(period: Period) throws {
        let calendar = try gregorian()
        let now = try date(calendar, 2026, 12, 23, 10)
        let start = try #require(period.interval(now: now, calendar: calendar)?.start)
        let entries = [
            entry("before", at: start.addingTimeInterval(-1), audio: 1_800),
            entry("across", at: start.addingTimeInterval(1_200), audio: 3_600),
        ]

        #expect(period.entries(in: entries, now: now, calendar: calendar).map(\.id) == ["across"])
        let activity = LibraryStatistics.Activity.compute(entries: entries, period: period, now: now, calendar: calendar)
        #expect(activity.buckets.first?.audioSeconds == 3_600)
        #expect(activity.buckets.reduce(0) { $0 + $1.entries } == 1)
    }

    @Test("every day of a month with a clock change gets its own step, and holds its own first and last minute")
    func daysAcrossAClockChange() throws {
        // Beirut's clocks skip midnight itself on 29 March 2026.
        for zone in ["Europe/Rome", "Asia/Beirut"] {
            let calendar = try gregorian(zone: zone)
            let now = try date(calendar, 2026, 3, 30, 10)
            let entries = try (1...31).flatMap { day in
                let whole = try #require(calendar.dateInterval(of: .day, for: try date(calendar, 2026, 3, day, 12)))
                return [entry("\(day)-first", at: whole.start), entry("\(day)-last", at: whole.end.addingTimeInterval(-60))]
            }
            let activity = LibraryStatistics.Activity.compute(entries: entries, period: .month, now: now, calendar: calendar)
            #expect(activity.buckets.map(\.entries) == [Int](repeating: 2, count: 31), "\(zone)")
        }
    }

    @Test("the whole library is drawn by month up to two years back, then by year, and nothing falls off either end")
    func wholeLibraryStep() throws {
        let calendar = try gregorian()
        let now = try date(calendar, 2026, 12, 23, 10)
        func activity(since year: Int, _ month: Int) throws -> LibraryStatistics.Activity {
            let entries = [entry("first", at: try date(calendar, year, month, 1)), entry("today", at: now)]
            return .compute(entries: entries, period: .all, now: now, calendar: calendar)
        }

        let young = try activity(since: 2026, 12)
        #expect(young.step == .month)
        #expect(young.buckets.count == 12)
        #expect(young.buckets.last?.entries == 2)

        let twoYears = try activity(since: 2025, 1)
        #expect(twoYears.step == .month)
        #expect(twoYears.buckets.count == 24)
        #expect(twoYears.buckets.first?.entries == 1)

        let older = try activity(since: 2024, 12)
        #expect(older.step == .year)
        #expect(older.buckets.map(\.entries) == [1, 0, 1])
    }
}
