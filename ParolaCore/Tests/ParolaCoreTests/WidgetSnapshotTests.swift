import Foundation
import Testing
@testable import ParolaCore

@Suite("Widget snapshot")
struct WidgetSnapshotTests {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        calendar.firstWeekday = 2
        return calendar
    }

    private func makeDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("parola-widget-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func entry(_ id: String, at date: Date, seconds: Double, words: Int, summary: String? = nil, deleted: Bool = false) -> LibraryEntry {
        var manifest = ParolaDocument.Manifest(
            createdAt: date, originalAudioName: "\(id).m4a", modelName: "tiny", language: "en"
        )
        manifest.durationSeconds = seconds
        manifest.wordCount = words
        manifest.shortSummary = summary
        if deleted { manifest.deletedAt = date }
        return LibraryEntry(id: id, bundleURL: URL(fileURLWithPath: "/tmp/\(id).parola"), manifest: manifest)
    }

    @Test("the app's snapshot decodes in the widget")
    func roundTrip() throws {
        let directory = try makeDirectory()
        let snapshot = WidgetSnapshot(
            recents: [.init(id: "a", title: "Standup", date: Date(timeIntervalSince1970: 1_000), durationSeconds: 90, summary: "Moved to Thursday.")],
            week: .init(words: 120, minutes: 4, start: Date(timeIntervalSince1970: 0), end: Date(timeIntervalSince1970: 604_800)),
            liveCaptionsOn: true
        )

        #expect(WidgetSnapshotStore.write(snapshot, to: directory))
        #expect(WidgetSnapshotStore.read(from: directory) == snapshot)
    }

    @Test("once the stored week is over the widget shows zero for the new one")
    func weekRollsOver() {
        let snapshot = WidgetSnapshot(
            recents: [],
            week: .init(words: 120, minutes: 4, start: Date(timeIntervalSince1970: 0), end: Date(timeIntervalSince1970: 604_800)),
            liveCaptionsOn: false
        )

        #expect(snapshot.resolved(at: Date(timeIntervalSince1970: 604_799)).week.words == 120)
        #expect(snapshot.resolved(at: Date(timeIntervalSince1970: 604_800)).week.words == 0)
    }

    @Test("with no container nothing is written and nothing is read")
    func noContainer() {
        #expect(WidgetSnapshotStore.write(.empty, to: nil) == false)
        #expect(WidgetSnapshotStore.read(from: nil) == nil)
    }

    @Test("the week's words and minutes match LibraryStatistics, and the latest three are newest first")
    func weekMatchesStatistics() {
        let calendar = calendar
        let now = calendar.date(from: DateComponents(year: 2026, month: 11, day: 4, hour: 12))!
        let monday = calendar.date(from: DateComponents(year: 2026, month: 11, day: 2, hour: 9))!
        let lastSunday = calendar.date(from: DateComponents(year: 2026, month: 11, day: 1, hour: 20))!
        let entries = [
            entry("old", at: lastSunday, seconds: 600, words: 900),
            entry("mon", at: monday, seconds: 120, words: 300, summary: "Short one."),
            entry("tue", at: now.addingTimeInterval(-3600), seconds: 180, words: 450),
            entry("gone", at: now.addingTimeInterval(-60), seconds: 3_000, words: 5_000, deleted: true)
        ]

        let snapshot = WidgetSnapshot.make(entries: entries, liveCaptionsOn: false, title: \.title, now: now, calendar: calendar)

        let statistics = LibraryStatistics.compute(entries: entries, now: now, calendar: calendar)
        let thisWeek = statistics.dailyActivity.filter { $0.start >= monday.addingTimeInterval(-9 * 3600) }.reduce(0) { $0 + $1.audioSeconds }
        #expect(snapshot.week.minutes == Int((thisWeek / 60).rounded()))
        #expect(snapshot.week.minutes == 5)
        #expect(snapshot.week.words == 750)
        #expect(snapshot.recents.map(\.id) == ["tue", "mon", "old"])
        #expect(snapshot.recents[1].summary == "Short one.")
    }
}
