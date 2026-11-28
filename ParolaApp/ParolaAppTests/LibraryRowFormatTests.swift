import Foundation
import Testing
import ParolaCore
@testable import Parola

@Suite("Library row format")
struct LibraryRowFormatTests {
    private let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Rome")!
        return calendar
    }()
    private let english = Locale(identifier: "en_US")

    private func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 12, _ minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
    }

    private var now: Date { date(2026, 9, 30, 10) }

    @Test("this morning is Today and late last night is Yesterday")
    func todayAndYesterday() {
        #expect(LibraryDateGroups.bucket(for: date(2026, 9, 30, 0, 1), now: now, calendar: calendar) == .today)
        #expect(LibraryDateGroups.bucket(for: date(2026, 9, 29, 23, 59), now: now, calendar: calendar) == .yesterday)
    }

    @Test("Previous 7 Days ends at midnight seven days back")
    func weekEdge() {
        #expect(LibraryDateGroups.bucket(for: date(2026, 9, 23, 0, 0), now: now, calendar: calendar) == .previousWeek)
        #expect(LibraryDateGroups.bucket(for: date(2026, 9, 22, 23, 59), now: now, calendar: calendar) == .previousMonth)
    }

    @Test("older takes group by month, naming the year only when it isn't this one")
    func months() {
        let august = LibraryDateGroups.bucket(for: date(2026, 8, 20), now: now, calendar: calendar)
        #expect(august == .month(year: 2026, month: 8))
        #expect(LibraryDateGroups.title(for: august, now: now, calendar: calendar, locale: english) == "August")
        let december = LibraryDateGroups.bucket(for: date(2025, 12, 3), now: now, calendar: calendar)
        #expect(LibraryDateGroups.title(for: december, now: now, calendar: calendar, locale: english) == "December 2025")
    }

    @Test("lengths read as words, never as a clock")
    func durationWords() {
        #expect(LibraryRowFormat.duration(nil) == nil)
        #expect(LibraryRowFormat.duration(0) == nil)
        #expect(LibraryRowFormat.duration(0.4) == "<1 s")
        #expect(LibraryRowFormat.duration(8) == "8 s")
        #expect(LibraryRowFormat.duration(59.9) == "59 s")
        #expect(LibraryRowFormat.duration(60) == "1 min")
        #expect(LibraryRowFormat.duration(38 * 60 + 20) == "38 min")
        #expect(LibraryRowFormat.duration(3600) == "1 h")
        #expect(LibraryRowFormat.duration(4320) == "1 h 12 min")
    }

    /// A damaged manifest can carry any number; converting infinity to a count of seconds would trap.
    @Test("a length that isn't a real number shows nothing")
    func durationOfNonsense() {
        #expect(LibraryRowFormat.duration(.infinity) == nil)
        #expect(LibraryRowFormat.duration(.nan) == nil)
        #expect(LibraryRowFormat.duration(-5) == nil)
        #expect(LibraryRowFormat.subtitle(count: 2, totalSeconds: .infinity) == "2 transcripts")
    }

    @Test("a row under Today shows the time; under an older header, weekday or date")
    func whenUnderHeaders() {
        let morning = date(2026, 9, 30, 9, 5)
        let time = LibraryRowFormat.when(morning, under: .today, now: now, calendar: calendar, locale: english)
        #expect(time.hasPrefix("9:05"))
        #expect(time.hasSuffix("AM"))
        let friday = date(2026, 9, 25, 16, 40)
        #expect(LibraryRowFormat.when(friday, under: .previousWeek, now: now, calendar: calendar, locale: english)
            .hasPrefix("Fri"))
        let pinned = date(2026, 9, 29, 18, 0)
        #expect(LibraryRowFormat.when(pinned, under: nil, now: now, calendar: calendar, locale: english)
            .hasPrefix("Yesterday"))
    }

    @Test("a short time drops the leading zero a 24-hour region's hour field would add")
    func shortTimesHaveNoLeadingZero() {
        let englishInItaly = Locale(identifier: "en_US@rg=itzzzz")
        let morning = date(2026, 9, 30, 9, 31)
        #expect(LibraryRowFormat.when(morning, under: .today, now: now, calendar: calendar, locale: englishInItaly) == "9:31")
        #expect(LibraryRowFormat.when(morning, under: nil, now: now, calendar: calendar, locale: englishInItaly) == "Today 9:31")
        let yesterday = date(2026, 9, 29, 9, 31)
        #expect(LibraryRowFormat.when(yesterday, under: .yesterday, now: now, calendar: calendar, locale: englishInItaly) == "9:31")
        #expect(LibraryRowFormat.when(yesterday, under: nil, now: now, calendar: calendar, locale: englishInItaly) == "Yesterday 9:31")
    }

    @Test("a Previous 7 Days row gives its weekday and the short time, with no leading zero")
    func weekRowsUseTheShortTime() {
        let morning = date(2026, 9, 25, 9, 33)
        let englishInItaly = Locale(identifier: "en_US@rg=itzzzz")
        #expect(LibraryRowFormat.when(morning, under: .previousWeek, now: now, calendar: calendar, locale: englishInItaly) == "Fri 9:33")
        #expect(LibraryRowFormat.when(morning, under: nil, now: now, calendar: calendar, locale: englishInItaly) == "Fri 9:33")
        let today = LibraryRowFormat.when(date(2026, 9, 30, 9, 33), under: .today, now: now, calendar: calendar, locale: englishInItaly)
        #expect(today == "9:33", "the same time a Today row shows")
        #expect(LibraryRowFormat.when(morning, under: .previousWeek, now: now, calendar: calendar, locale: Locale(identifier: "it_IT")) == "Ven 9:33")
    }

    @Test("under a month header a row gives its day, and the year only when it isn't this one")
    func whenUnderMonths() {
        let august = date(2026, 8, 20)
        #expect(LibraryRowFormat.when(august, under: .month(year: 2026, month: 8), now: now, calendar: calendar, locale: english)
            == "Aug 20")
        let december = date(2025, 12, 3)
        #expect(LibraryRowFormat.when(december, under: .month(year: 2025, month: 12), now: now, calendar: calendar, locale: english)
            == "Dec 3, 2025")
    }

    /// Italian writes weekdays in lower case mid-sentence; a label standing on its own starts with a capital.
    @Test("an Italian weekday stands on its own with a capital")
    func italianWeekday() {
        let friday = date(2026, 9, 25, 16, 40)
        let italian = Locale(identifier: "it_IT")
        #expect(LibraryRowFormat.when(friday, under: .previousWeek, now: now, calendar: calendar, locale: italian)
            == "Ven 16:40")
    }

    @Test("VoiceOver hears a length in words, to the unit the row shows")
    func spokenDurations() {
        let english = Locale(identifier: "en_US")
        #expect(LibraryRowFormat.spokenDuration(4_320, locale: english) == "1 hour, 12 minutes")
        #expect(LibraryRowFormat.spokenDuration(38 * 60 + 20, locale: english) == "38 minutes", "the row shows 38 min")
        #expect(LibraryRowFormat.spokenDuration(3_600, locale: english) == "1 hour")
        #expect(LibraryRowFormat.spokenDuration(8, locale: english) == "8 seconds")
        #expect(LibraryRowFormat.spokenDuration(nil, locale: english) == nil)
        #expect(LibraryRowFormat.spokenDuration(.infinity, locale: english) == nil)
        let italian = Locale(identifier: "it_IT")
        #expect(LibraryRowFormat.spokenDuration(4_320, locale: italian) == "1 ora e 12 minuti")
        #expect(LibraryRowFormat.spokenDuration(8, locale: italian) == "8 secondi")
    }

    @Test("VoiceOver says a row shown as <1 s is less than a second")
    func spokenSubSecond() throws {
        let path = try #require(Bundle.main.path(forResource: "it", ofType: "lproj"))
        let italianBundle = try #require(Bundle(path: path))

        #expect(LibraryRowFormat.duration(0.4) == "<1 s")
        #expect(LibraryRowFormat.spokenDuration(0.4, locale: Locale(identifier: "en_US")) == "less than a second")
        #expect(LibraryRowFormat.spokenDuration(0.4, bundle: italianBundle, locale: Locale(identifier: "it_IT")) == "meno di un secondo")
        #expect(LibraryRowFormat.spokenDuration(1.2, locale: Locale(identifier: "en_US")) == "1 second")
    }

    @Test("a row reads as one sentence: title, marks, what it says, when and how long")
    func spokenRow() throws {
        let manifest = ParolaDocument.Manifest(
            createdAt: date(2026, 9, 30, 9, 33),
            originalAudioName: "standup.m4a",
            title: "Standup",
            modelName: "stub",
            language: "it",
            labels: ["Work", "Research"],
            pinned: true,
            durationSeconds: 4_320
        )
        let entry = LibraryEntry(id: "spoken", bundleURL: URL(fileURLWithPath: "/tmp/LibraryRowFormatTests/spoken.parola"), manifest: manifest)
        let row = LibraryRowDisplay(entry: entry, excerpt: "We agreed to ship on Friday.", when: "9:33", usualLanguage: "EN")
        let italianName = try #require(row.language)
        let label = LibraryRowFormat.spokenLabel(for: row, detail: [row.excerpt ?? ""])
        #expect(label == "Standup, Pinned, Work, Research, \(italianName), We agreed to ship on Friday., 9:33, \(row.spokenDuration ?? "")")
        #expect(row.spokenDuration == LibraryRowFormat.spokenDuration(4_320))
    }

    @Test("a filed row names its folder after the labels")
    func spokenRowNamesFolder() {
        let manifest = ParolaDocument.Manifest(
            createdAt: date(2026, 9, 30, 9, 33), originalAudioName: "standup.m4a", title: "Standup", modelName: "stub",
            language: "en", labels: ["Work"], durationSeconds: 60
        )
        let entry = LibraryEntry(id: "filed", bundleURL: URL(fileURLWithPath: "/tmp/LibraryRowFormatTests/filed.parola"), manifest: manifest)
        let badge = LibraryFolderBadge(id: UUID(), name: "Acme", path: "Clients › Acme")
        let row = LibraryRowDisplay(entry: entry, when: "9:33", usualLanguage: "EN", folder: badge)
        #expect(LibraryRowFormat.spokenLabel(for: row, detail: []) == "Standup, Work, In Clients › Acme, 9:33, \(row.spokenDuration ?? "")")
    }

    @Test("the usual language is the most common; a tie goes to the first code alphabetically")
    func usualLanguage() {
        #expect(LibraryRowFormat.usualLanguage(codes: ["en", "it", "en"]) == "en")
        #expect(LibraryRowFormat.usualLanguage(codes: ["it", "en"]) == "en")
        #expect(LibraryRowFormat.usualLanguage(codes: []) == nil)
    }

    @Test("the header subtitle counts transcripts and their total length")
    func subtitle() {
        #expect(LibraryRowFormat.subtitle(count: 14, totalSeconds: 7 * 3600 + 25 * 60) == "14 transcripts · 7 h 25 min")
        #expect(LibraryRowFormat.subtitle(count: 1, totalSeconds: 8) == "1 transcript · 8 s")
        #expect(LibraryRowFormat.subtitle(count: 3, totalSeconds: 0) == "3 transcripts")
    }

    @Test("the subtitle reads naturally in Italian")
    func italianSubtitle() throws {
        let path = try #require(Bundle.main.path(forResource: "it", ofType: "lproj"))
        let italian = try #require(Bundle(path: path))
        #expect(LibraryRowFormat.subtitle(count: 14, totalSeconds: 7 * 3600 + 25 * 60, bundle: italian)
            == "14 trascrizioni · 7 h 25 min")
        #expect(LibraryRowFormat.subtitle(count: 1, totalSeconds: 8, bundle: italian) == "1 trascrizione · 8 s")
    }

    @Test("a thousand entries group in one pass, in order")
    func thousandEntries() {
        let dates = (0..<1_000).map { now.addingTimeInterval(-Double($0) * 3 * 3600) }
        let buckets = dates.map { LibraryDateGroups.bucket(for: $0, now: now, calendar: calendar) }
        var seen: [LibraryDateBucket] = []
        for bucket in buckets where seen.last != bucket { seen.append(bucket) }
        #expect(Set(seen).count == seen.count)
    }
}
