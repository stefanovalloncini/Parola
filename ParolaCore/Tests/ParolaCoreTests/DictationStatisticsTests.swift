import Foundation
import Testing
@testable import ParolaCore

@Suite("Dictation statistics")
struct DictationStatisticsTests {
    private static let reference = Date(timeIntervalSince1970: 1_800_000_000)
    private static let calendar = Calendar(identifier: .gregorian)

    private func dictation(
        _ id: String,
        app: String? = nil,
        words: Int? = 100,
        seconds: Double? = 60,
        daysAgo: Double = 0,
        category: EntryCategory = .dictation,
        deleted: Bool = false
    ) -> LibraryEntry {
        var manifest = ParolaDocument.Manifest(
            createdAt: Self.reference.addingTimeInterval(-daysAgo * 86_400),
            originalAudioName: "\(id).wav",
            modelName: "whisper",
            language: "en",
            category: category,
            deletedAt: deleted ? Self.reference : nil,
            durationSeconds: seconds
        )
        manifest.wordCount = words
        manifest.sourceAppBundleID = app
        return LibraryEntry(id: id, bundleURL: URL(fileURLWithPath: "/tmp/\(id).parola"), manifest: manifest)
    }

    private func compute(
        _ entries: [LibraryEntry],
        span: LibraryStatistics.Span = .last30Days,
        appName: (String) -> String = LibraryStatistics.Dictation.fallbackName(for:)
    ) -> LibraryStatistics.Dictation {
        LibraryStatistics.Dictation.compute(
            entries: entries, span: span, now: Self.reference, calendar: Self.calendar, appName: appName
        )
    }

    @Test("only the range's dictations count: older ones, other kinds and deleted ones are left out")
    func rangeKeepsItsOwnDictations() {
        let entries = [
            dictation("today", words: 100),
            dictation("last-week", words: 50, daysAgo: 7),
            dictation("two-months", words: 1_000, daysAgo: 60),
            dictation("meeting", words: 5_000, category: .meeting),
            dictation("thrown-away", words: 700, deleted: true),
        ]

        let month = compute(entries)
        #expect(month.dictations == 2)
        #expect(month.words == 150)

        let year = compute(entries, span: .last12Months)
        #expect(year.dictations == 3)
        #expect(year.words == 1_150)
    }

    @Test("a dictation dated after now is left out, as the chart leaves it out")
    func futureDictationIsLeftOut() {
        let summary = compute([dictation("now", words: 100), dictation("tomorrow", app: "com.apple.mail", words: 500, daysAgo: -1)])
        #expect(summary.dictations == 1)
        #expect(summary.words == 100)
        #expect(summary.apps.isEmpty)
    }

    @Test("the thirty-day span starts on the same day the activity chart does")
    func spanMatchesTheChart() {
        let stats = LibraryStatistics.compute(entries: [dictation("a")], now: Self.reference, calendar: Self.calendar)
        let start = LibraryStatistics.Span.last30Days.start(now: Self.reference, calendar: Self.calendar)
        #expect(stats.dailyActivity.first?.start == start)
        let months = LibraryStatistics.Span.last12Months.start(now: Self.reference, calendar: Self.calendar)
        #expect(stats.monthlyActivity.first?.start == months)
    }

    @Test("pace is words per minute of the dictations' own length, rounded")
    func paceIsWordsPerMinute() {
        let summary = compute([
            dictation("a", words: 150, seconds: 60),
            dictation("b", words: 101, seconds: 60),
        ])
        #expect(summary.wordsPerMinute == 126)
    }

    @Test("a dictation without a length counts in the words but not in the pace")
    func pacelessDictationStillCountsWords() {
        let summary = compute([
            dictation("timed", words: 120, seconds: 90),
            dictation("no-length", words: 400, seconds: nil),
            dictation("zero-length", words: 30, seconds: 0),
            dictation("no-words", words: nil, seconds: 600),
        ])
        #expect(summary.dictations == 4)
        #expect(summary.words == 550)
        #expect(summary.wordsPerMinute == 80)
    }

    @Test("under a minute of dictation has no pace")
    func shortRangeHasNoPace() {
        let summary = compute([dictation("a", words: 40, seconds: 20), dictation("b", words: 30, seconds: 25)])
        #expect(summary.words == 70)
        #expect(summary.wordsPerMinute == nil)
    }

    @Test("apps are ordered by words, ties by name, and stop at five")
    func topFiveAppsWithATie() {
        let names = [
            "com.example.zebra": "Zebra", "com.example.apple": "Apple", "com.example.mail": "Mail",
            "com.example.notes": "Notes", "com.example.slack": "Slack", "com.example.xcode": "Xcode",
            "com.example.pages": "Pages",
        ]
        let summary = compute([
            dictation("1", app: "com.example.mail", words: 500),
            dictation("2", app: "com.example.notes", words: 300),
            dictation("3", app: "com.example.notes", words: 100),
            dictation("4", app: "com.example.zebra", words: 200),
            dictation("5", app: "com.example.apple", words: 200),
            dictation("6", app: "com.example.slack", words: 150),
            dictation("7", app: "com.example.xcode", words: 90),
            dictation("8", app: "com.example.pages", words: 10),
        ], appName: { names[$0] ?? $0 })

        #expect(summary.apps.map(\.name) == ["Mail", "Notes", "Apple", "Zebra", "Slack"])
        #expect(summary.apps.map(\.words) == [500, 400, 200, 200, 150])
        #expect(summary.apps.first?.bundleID == "com.example.mail")
    }

    @Test("a dictation with no app counts in the totals and in no row")
    func dictationWithoutAnApp() {
        let summary = compute([
            dictation("mail", app: "com.apple.mail", words: 80),
            dictation("unknown", app: nil, words: 500),
        ])
        #expect(summary.words == 580)
        #expect(summary.apps == [.init(bundleID: "com.apple.mail", name: "Mail", words: 80)])

        #expect(compute([dictation("unknown", app: nil)]).apps.isEmpty)
    }

    @Test("a library with no dictations adds up to nothing")
    func noDictations() {
        let summary = compute([dictation("t", category: .transcription), dictation("m", category: .meeting)])
        #expect(summary == .none)
        #expect(compute([]) == .none)
    }

    @Test("an app nobody has installed is named after the identifier's last part")
    func fallbackName() {
        #expect(LibraryStatistics.Dictation.fallbackName(for: "com.apple.mail") == "Mail")
        #expect(LibraryStatistics.Dictation.fallbackName(for: "com.tinyspeck.slackmacgap") == "Slackmacgap")
        #expect(LibraryStatistics.Dictation.fallbackName(for: "com.example.myApp") == "MyApp")
        #expect(LibraryStatistics.Dictation.fallbackName(for: "standalone") == "Standalone")
        #expect(LibraryStatistics.Dictation.fallbackName(for: "com.example.") == "com.example.")
    }
}
