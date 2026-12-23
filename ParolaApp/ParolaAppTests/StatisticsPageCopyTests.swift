import Foundation
import Testing
import ParolaCore
@testable import Parola

@Suite("Statistics page copy")
struct StatisticsPageCopyTests {
    private let english = Locale(identifier: "en_US")
    private let day = Date(timeIntervalSince1970: 1_757_635_200)

    @Test("the timing note says when timing started and how much of the library it covers")
    func timingNamesTheGap() {
        let partial = LibraryStatistics.Coverage(count: 4, total: 27, since: day)
        let note = StatisticsCopy.timing(partial, locale: english) ?? ""
        #expect(note.hasPrefix("Timing recorded since "))
        #expect(note.hasSuffix(" · 4 / 27 transcripts"))
    }

    @Test("a fully timed library has no timing note, and an untimed one says what will happen")
    func timingEdges() {
        #expect(StatisticsCopy.timing(LibraryStatistics.Coverage(count: 3, total: 3, since: day), locale: english) == nil)
        #expect(
            StatisticsCopy.timing(LibraryStatistics.Coverage(count: 0, total: 9, since: nil), locale: english)
                == "No run has been timed yet — new transcriptions record how long they take."
        )
    }

    @Test("in a shorter period the note counts the timed runs and never says since when")
    func timingInAPeriod() {
        let partial = LibraryStatistics.Coverage(count: 4, total: 27, since: day)
        #expect(StatisticsCopy.timing(partial, in: .week, locale: english) == "Timing recorded for 4 of 27 transcripts")
        #expect(StatisticsCopy.timing(LibraryStatistics.Coverage(count: 3, total: 3, since: day), in: .year, locale: english) == nil)
    }

    @Test("the Words tile names the count's gap, or that there is no count yet, and says nothing when all are counted")
    func wordsNote() {
        #expect(StatisticsCopy.words(countedFor: 1_374, entries: 1_431, locale: english) == "Counted in 1,374 of 1,431")
        #expect(StatisticsCopy.words(countedFor: 0, entries: 3, locale: english) == "Not counted yet")
        #expect(StatisticsCopy.words(countedFor: 3, entries: 3, locale: english) == nil)
    }

    @Test("the chart reads out its transcripts and audio, and an empty period says so")
    func activityCaption() {
        #expect(StatisticsCopy.nothingTranscribed(in: .week) == "Nothing transcribed this week")
        #expect(StatisticsCopy.nothingTranscribed(in: .year) == "Nothing transcribed this year")
        #expect(StatisticsCopy.activity(entries: 1, audioSeconds: 600, locale: english) == "1 transcript · 10 min of audio")
        #expect(StatisticsCopy.activity(entries: 4, audioSeconds: 4_800, locale: english) == "4 transcripts · 1 h 20 min of audio")
    }

    @Test("the hover card names the bucket, its count and its audio, or says the bucket is empty")
    func hoverCard() {
        #expect(StatisticsCopy.bucket(label: "18 Sep", entries: 0, audioSeconds: 0, locale: english) == "18 Sep · Nothing transcribed")
        #expect(StatisticsCopy.bucket(label: "18 Sep", entries: 1, audioSeconds: 600, locale: english) == "18 Sep · 1 transcript · 10 min")
        #expect(StatisticsCopy.bucket(label: "Sep 2026", entries: 3, audioSeconds: 4_800, locale: english) == "Sep 2026 · 3 transcripts · 1 h 20 min")
    }
}
