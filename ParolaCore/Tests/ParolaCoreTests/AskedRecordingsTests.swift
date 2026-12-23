import Foundation
import Testing
@testable import ParolaCore

@Suite("Which recordings a question means")
struct AskedRecordingsTests {
    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .iso8601)
        calendar.timeZone = TimeZone(identifier: "Europe/Rome")!
        return calendar
    }()

    /// A Wednesday.
    private static let now = calendar.date(from: DateComponents(year: 2026, month: 12, day: 23, hour: 21))!

    private func days(_ question: String) -> String? {
        let style = Date.ISO8601FormatStyle(timeZone: Self.calendar.timeZone).year().month().day()
        return AskedRecordings(question, now: Self.now, calendar: Self.calendar).period.map {
            "\($0.start.formatted(style)) \($0.end.addingTimeInterval(-1).formatted(style))"
        }
    }

    @Test("a time in the question is the time the recordings were made", arguments: [
        ("What did we talk about yesterday?", "2026-12-22 2026-12-22"), ("Cosa ho registrato ieri?", "2026-12-22 2026-12-22"),
        ("What happened last week?", "2026-12-14 2026-12-20"), ("Was war letzte Woche?", "2026-12-14 2026-12-20"),
        ("What was decided on Monday?", "2026-12-21 2026-12-21"), ("Summarize Monday's meeting", "2026-12-21 2026-12-21"),
        ("What did I record last Friday?", "2026-12-18 2026-12-18"), ("last Wednesday", "2026-12-16 2026-12-16"),
        ("What did I record in November?", "2026-11-01 2026-11-30"), ("¿Qué grabé el 9 de diciembre?", "2026-12-09 2026-12-09"),
        ("the meeting on November 16", "2026-11-16 2026-11-16"), ("What did we say two weeks ago?", "2026-12-07 2026-12-13"),
        ("Qu'est-ce que j'ai enregistré il y a trois jours ?", "2026-12-20 2026-12-20"),
    ])
    func periods(question: String, expected: String) {
        #expect(days(question) == expected)
    }

    @Test("a time still to come, and a month's name that is another word, are no period", arguments: [
        "What happens next Monday?", "Cosa facciamo lunedì prossimo?", "May I see the plan?", "Who marched?",
    ])
    func notPeriods(question: String) {
        #expect(days(question) == nil)
    }

    @Test("the newest are told by one or many, and only what was said is left to look for")
    func newest() {
        let one = AskedRecordings("Fammi un riassunto dell'ultima riunione Heron", now: Self.now)
        #expect(one.newest == 1 && one.onlyMeetings && one.terms == ["heron"])
        let many = AskedRecordings("What are my latest recordings about?", now: Self.now)
        #expect(many.newest == .max && many.terms.isEmpty)
        #expect(AskedRecordings("How many recordings do I have?", now: Self.now).counts)
        #expect(AskedRecordings("What happened last week?", now: Self.now).newest == nil)
    }
}
