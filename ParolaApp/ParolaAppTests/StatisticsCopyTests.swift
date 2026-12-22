import Foundation
import Testing
import ParolaCore
@testable import Parola

@Suite("Statistics copy")
struct StatisticsCopyTests {
    private let english = Locale(identifier: "en_US")

    @Test("a speed is always a multiple of real time, never a bare ratio")
    func speedReadsAsAMultiple() {
        #expect(StatisticsCopy.speed(16, locale: english) == "16×\u{00A0}real time")
        #expect(StatisticsCopy.speed(1.24, locale: english) == "1.2×\u{00A0}real time")
        #expect(StatisticsCopy.speed(nil, locale: english) == nil)
    }

    @Test("the inspector's value pairs the wall time with the speed")
    func transcribedInPairsTimeAndSpeed() {
        #expect(
            StatisticsCopy.transcribedIn(seconds: 37, audioSeconds: 592, locale: english)
                == "37 s · 16×\u{00A0}real time"
        )
        #expect(
            StatisticsCopy.transcribedIn(seconds: 125, audioSeconds: 600, locale: english)
                == "2 min · 4.8×\u{00A0}real time"
        )
        #expect(StatisticsCopy.transcribedIn(seconds: 125, audioSeconds: 600, brief: true, locale: english) == "2 min · 4.8×")
    }

    @Test("the Dictation band's quiet line names the span, and an app row reads as one sentence")
    func dictationCopy() {
        #expect(StatisticsCopy.noDictation(range: .days30) == "Nothing dictated in the last 30 days")
        #expect(StatisticsCopy.noDictation(range: .months12) == "Nothing dictated in the last 12 months")
        #expect(StatisticsCopy.appRow(name: "Mail", words: 1_240, locale: english) == "Mail, 1,240 words")
        #expect(StatisticsCopy.appRow(name: "Notes", words: 1, locale: english) == "Notes, 1 word")
    }

    @Test("an app that is not installed is named after the identifier's last part, and looked up once")
    @MainActor
    func uninstalledAppName() {
        #expect(SourceAppIcon.displayName(forBundleID: "com.example.parola-not-installed") == "Parola-not-installed")

        let names = SourceAppNameCache { _ in "Mail" }
        #expect(names.name(for: "com.apple.mail") == "Mail")
        #expect(names.name(for: "com.apple.mail") == "Mail")
        #expect(names.resolveCount == 1)
    }

    @Test("without a media duration the value is just the wall time")
    func transcribedInWithoutAudio() {
        #expect(StatisticsCopy.transcribedIn(seconds: 125, audioSeconds: nil, locale: english) == "2 min")
        #expect(StatisticsCopy.transcribedIn(seconds: 125, audioSeconds: 0, locale: english) == "2 min")
    }
}
