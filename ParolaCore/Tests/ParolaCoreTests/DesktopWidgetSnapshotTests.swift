import Foundation
import Testing
@testable import ParolaCore

@Suite("Desktop widget snapshot")
struct DesktopWidgetSnapshotTests {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }

    private func date(day: Int, hour: Int, minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute))!
    }

    private func entry(
        _ id: String, at date: Date, seconds: Double, words: Int, category: EntryCategory = .transcription, deleted: Bool = false
    ) -> LibraryEntry {
        var manifest = ParolaDocument.Manifest(createdAt: date, originalAudioName: "\(id).m4a", modelName: "tiny", language: "en")
        manifest.durationSeconds = seconds
        manifest.wordCount = words
        manifest.category = category
        if deleted { manifest.deletedAt = date }
        return LibraryEntry(id: id, bundleURL: URL(fileURLWithPath: "/tmp/\(id).parola"), manifest: manifest)
    }

    private func makeDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("parola-desktop-widget-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private var library: [LibraryEntry] {
        [
            entry("meeting", at: date(day: 9, hour: 9), seconds: 1_800, words: 4_000, category: .meeting),
            entry("note", at: date(day: 9, hour: 11), seconds: 30, words: 70, category: .dictation),
            entry("file", at: date(day: 9, hour: 10), seconds: 600, words: 1_200),
            entry("yesterday", at: date(day: 8, hour: 22), seconds: 3_600, words: 9_000),
            entry("yesterday-note", at: date(day: 8, hour: 23), seconds: 20, words: 40, category: .dictation),
            entry("note-2", at: date(day: 9, hour: 11, minute: 30), seconds: 12, words: 25, category: .dictation),
            entry("gone", at: date(day: 9, hour: 12), seconds: 900, words: 2_000, deleted: true),
        ]
    }

    @Test("the last transcript is the newest entry that isn't a dictation or deleted, in whatever order the list comes")
    func latestSkipsDictationAndDeleted() {
        #expect(DesktopWidgetSnapshot.latestEntry(in: library)?.id == "file")
        #expect(DesktopWidgetSnapshot.latestEntry(in: library.reversed())?.id == "file")
        let dictations = library.filter { $0.category == .dictation }
        #expect(DesktopWidgetSnapshot.latestEntry(in: dictations) == nil)
    }

    @Test("today counts the words dictated since midnight and the minutes the Statistics page draws for today")
    func todayMatchesStatistics() {
        let now = date(day: 9, hour: 13)
        let today = DesktopWidgetSnapshot.today(of: library, showsDictation: true, now: now, calendar: calendar)

        let statistics = LibraryStatistics.compute(entries: library, now: now, calendar: calendar)
        let drawn = statistics.dailyActivity.last?.audioSeconds ?? 0
        #expect(today.wordsDictated == 95)
        #expect(today.minutesTranscribed == Int((drawn / 60).rounded()))
        #expect(today.minutesTranscribed == 41)
        #expect(today.end == date(day: 10, hour: 0))
    }

    @Test("with titles hidden no text of the transcript is written, only its date and length")
    func titlesHidden() throws {
        let text = DesktopWidgetSnapshot.LatestText(id: "file", title: "Budget review", firstLine: "We spent too much on chairs.")
        let shown = DesktopWidgetSnapshot.make(
            entries: library, latestText: text, showsTitles: true, showsDictation: true, canRecord: true, take: nil,
            now: date(day: 9, hour: 13), calendar: calendar
        )
        let hidden = DesktopWidgetSnapshot.make(
            entries: library, latestText: text, showsTitles: false, showsDictation: true, canRecord: true, take: nil,
            now: date(day: 9, hour: 13), calendar: calendar
        )

        #expect(shown.latest?.title == "Budget review")
        #expect(shown.latest?.firstLine == "We spent too much on chairs.")
        #expect(hidden.latest == .init(id: "file", title: nil, firstLine: nil, date: date(day: 9, hour: 10), durationSeconds: 600))
        let json = String(decoding: try JSONEncoder().encode(hidden), as: UTF8.self)
        #expect(!json.contains("Budget"))
        #expect(!json.contains("chairs"))
    }

    @Test("with dictation switched off the snapshot holds no dictation figure")
    func dictationHidden() throws {
        let snapshot = DesktopWidgetSnapshot.make(
            entries: library, latestText: nil, showsTitles: true, showsDictation: false, canRecord: true, take: nil,
            now: date(day: 9, hour: 13), calendar: calendar
        )

        #expect(snapshot.today.wordsDictated == nil)
        #expect(snapshot.today.minutesTranscribed == 41)
        let json = String(decoding: try JSONEncoder().encode(snapshot), as: UTF8.self)
        #expect(!json.contains("wordsDictated"))
    }

    @Test("a title handed in for another entry never labels the newest one")
    func staleTextIgnored() {
        let stale = DesktopWidgetSnapshot.LatestText(id: "meeting", title: "Standup", firstLine: "Hello")
        let snapshot = DesktopWidgetSnapshot.make(
            entries: library, latestText: stale, showsTitles: true, showsDictation: true, canRecord: true, take: nil,
            now: date(day: 9, hour: 13), calendar: calendar
        )

        #expect(snapshot.latest?.id == "file")
        #expect(snapshot.latest?.title == nil)
    }

    @Test("the first line is the first one with words, trimmed and cut short")
    func firstLine() {
        #expect(DesktopWidgetSnapshot.firstLine(of: "\n  Hello there.  \nSecond line") == "Hello there.")
        #expect(DesktopWidgetSnapshot.firstLine(of: " \n\n ") == nil)
        let long = String(repeating: "word ", count: 60)
        let cut = DesktopWidgetSnapshot.firstLine(of: long)
        #expect(cut?.count ?? 0 <= DesktopWidgetSnapshot.firstLineLimit)
        #expect(cut?.hasSuffix("…") == true)
    }

    @Test("the app's snapshot reads back in the widget, and with no container nothing is written or read")
    func roundTrip() throws {
        let directory = try makeDirectory()
        let snapshot = DesktopWidgetSnapshot(
            latest: .init(id: "a", title: "Standup", firstLine: "Moved to Thursday.", date: Date(timeIntervalSince1970: 1_000), durationSeconds: 90),
            today: .init(wordsDictated: 120, minutesTranscribed: 4, end: Date(timeIntervalSince1970: 86_400)),
            take: .running(clockStart: Date(timeIntervalSince1970: 2_000)),
            canRecord: true
        )

        #expect(DesktopWidgetStore.write(snapshot, to: directory))
        #expect(DesktopWidgetStore.read(from: directory) == snapshot)
        var paused = snapshot
        paused.take = .paused(elapsed: 754)
        #expect(DesktopWidgetStore.write(paused, to: directory))
        #expect(DesktopWidgetStore.read(from: directory)?.take == .paused(elapsed: 754))
        #expect(DesktopWidgetStore.write(snapshot, to: nil) == false)
        #expect(DesktopWidgetStore.read(from: nil) == nil)
    }

    @Test("the app's first write leaves a key that later writes keep, and a widget's Record link carries it")
    func linkKey() throws {
        let directory = try makeDirectory()
        let snapshot = DesktopWidgetSnapshot(
            latest: nil, today: .init(wordsDictated: 1, minutesTranscribed: 1, end: .distantFuture), take: nil, canRecord: true
        )
        #expect(DesktopWidgetStore.linkKey(in: directory) == nil)
        #expect(DesktopWidgetStore.write(snapshot, to: directory))
        let key = try #require(DesktopWidgetStore.linkKey(in: directory))
        #expect(DesktopWidgetStore.write(snapshot, to: directory))

        #expect(DesktopWidgetStore.linkKey(in: directory) == key)
        #expect(DesktopWidgetLink.key(in: DesktopWidgetLink.record(scheme: "parola", key: key)) == key)
        #expect(DesktopWidgetLink.key(in: DesktopWidgetLink.record(scheme: "parola")) == nil)
    }

    @Test("a take left in the file by an app that is gone is not read")
    func takeOfAGoneApp() throws {
        let directory = try makeDirectory()
        let left = DesktopWidgetSnapshot(
            latest: nil, today: .init(wordsDictated: 1, minutesTranscribed: 1, end: .distantFuture),
            take: .running(clockStart: Date(timeIntervalSince1970: 2_000)), canRecord: true
        )
        try JSONEncoder().encode(left).write(to: directory.appendingPathComponent(DesktopWidgetSnapshot.fileName))
        #expect(DesktopWidgetStore.read(from: directory)?.take == nil)
        FileManager.default.createFile(atPath: directory.appendingPathComponent(DesktopWidgetStore.presenceFileName).path, contents: nil)
        #expect(DesktopWidgetStore.read(from: directory)?.take == nil, "a lock file nobody holds is what a crash leaves")
    }

    @Test("a widget shows the snapshot now and today's figures at zero from midnight, and asks again then")
    func timelineFromASnapshot() {
        let snapshot = DesktopWidgetSnapshot.make(
            entries: library, latestText: nil, showsTitles: true, showsDictation: true, canRecord: true, take: nil,
            now: date(day: 9, hour: 13), calendar: calendar
        )

        let plan = DesktopWidgetTimeline.plan(for: snapshot, now: date(day: 9, hour: 18), calendar: calendar)

        #expect(plan.entries.map(\.date) == [date(day: 9, hour: 18), date(day: 10, hour: 0)])
        #expect(plan.entries.first?.snapshot == snapshot)
        let midnight = plan.entries.last?.snapshot
        #expect(midnight?.today == .init(wordsDictated: 0, minutesTranscribed: 0, end: date(day: 11, hour: 0)))
        #expect(midnight?.latest == snapshot.latest)
        #expect(plan.reloadAt == date(day: 10, hour: 0))
    }

    @Test("a snapshot left from an earlier day shows zero today, and with none the widget only offers to open Parola")
    func staleAndMissing() {
        let snapshot = DesktopWidgetSnapshot.make(
            entries: library, latestText: nil, showsTitles: true, showsDictation: false, canRecord: true, take: nil,
            now: date(day: 9, hour: 13), calendar: calendar
        )

        let later = DesktopWidgetTimeline.plan(for: snapshot, now: date(day: 12, hour: 8), calendar: calendar)
        #expect(later.entries.first?.snapshot?.today == .init(wordsDictated: nil, minutesTranscribed: 0, end: date(day: 13, hour: 0)))
        #expect(later.reloadAt == date(day: 13, hour: 0))

        let none = DesktopWidgetTimeline.plan(for: nil, now: date(day: 9, hour: 13), calendar: calendar)
        #expect(none.entries == [.init(date: date(day: 9, hour: 13), snapshot: nil)])
        #expect(none.reloadAt == nil)
    }

    @Test("only a team-signed process holding the group's entitlement gets the container")
    func groupAccess() {
        let entitled = ["ABCDE12345.app.parola.shared"]
        #expect(DesktopWidgetStore.authorizedGroup(named: "app.parola.shared", teamID: "ABCDE12345", entitledGroups: entitled) == "ABCDE12345.app.parola.shared")
        #expect(DesktopWidgetStore.authorizedGroup(named: "app.parola.shared", teamID: nil, entitledGroups: entitled) == nil)
        #expect(DesktopWidgetStore.authorizedGroup(named: "app.parola.shared", teamID: "", entitledGroups: ["app.parola.shared"]) == nil)
        #expect(DesktopWidgetStore.authorizedGroup(named: "app.parola.shared", teamID: "OTHER00000", entitledGroups: entitled) == nil)
        #expect(DesktopWidgetStore.authorizedGroup(named: "app.parola.shared", teamID: "ABCDE12345", entitledGroups: []) == nil)
        #expect(DesktopWidgetStore.authorizedGroup(named: nil, teamID: "ABCDE12345", entitledGroups: entitled) == nil)
    }

    @Test("the widget's links name the app's scheme, the action and the entry")
    func links() throws {
        let record = DesktopWidgetLink.record(scheme: "parola-dev")
        #expect(record.absoluteString == "parola-dev://record")
        let open = DesktopWidgetLink.open(entry: "A B/1", scheme: "parola")
        let items = try #require(URLComponents(url: open, resolvingAgainstBaseURL: false)?.queryItems)
        #expect(open.host == "open")
        #expect(items == [URLQueryItem(name: "entry", value: "A B/1")])
        #expect(DesktopWidgetLink.app(scheme: "parola").absoluteString == "parola://open")
    }
}
