import Foundation
import Testing
@testable import ParolaCore

@Suite("Facts a text states")
struct StatedFactsTests {
    private func compare(_ said: String, _ reply: String, _ language: String, _ other: String? = nil) -> (lost: [String], added: [String]) {
        let said = StatedFacts(in: said, language: language), reply = StatedFacts(in: reply, language: other ?? language)
        return (said.lost(in: reply).map(\.text), said.added(by: reply).map(\.text))
    }

    @Test("one fact is the same in words and in digits", arguments: [
        ("en", "half past five", "17:30"), ("en", "quarter to five", "4:45 PM"), ("en", "before ten to eight", "before 7:50"),
        ("en", "one thousand two hundred and fifty euros", "€1,250"), ("en", "by the twenty-third of March", "by 23/03"),
        ("en", "0 7 7 0 0, 9 0 0 1 2 3", "07700-900-123"), ("en", "twenty twenty-six", "2026"), ("en", "two and a half million", "2,500,000"),
        ("en", "an hour and a half", "90 minutes"), ("en", "write to anna dot b at example dot com", "write to anna.b@example.com"),
        ("it", "alle cinque e mezza", "alle 17:30"), ("it", "alle otto meno un quarto", "alle 7.45"), ("it", "milleduecento euro", "1.200 €"),
        ("it", "cinque euro e cinquanta", "5,50 €"), ("it", "tutti e due", "entrambi"), ("it", "il venti per cento", "il 20%"),
        ("es", "las diez menos cuarto", "las 9:45"), ("es", "treinta y cinco euros", "35 €"), ("es", "el siete de mayo", "el 7/5"),
        ("es", "a las siete menos diez, no a y cuarto", "a las 6:50, no a las 7:15"),
        ("fr", "neuf heures et quart", "21 h 15"), ("fr", "quatre-vingt-douze places", "92 places"), ("fr", "six heures moins vingt", "5h40"),
        ("de", "um halb sechs", "um 17:30 Uhr"), ("de", "fünf vor halb acht", "7:25"), ("de", "hundertneunundzwanzig Euro", "129 €"),
        ("de", "am zwanzigsten April", "am 20. April"),
    ])
    func same(language: String, said: String, reply: String) {
        for (one, two) in [(said, reply), (reply, said)] {
            let result = compare(one, two, language)
            #expect(result.lost.isEmpty && result.added.isEmpty, "\(one) → \(two): lost \(result.lost), added \(result.added)")
        }
    }

    @Test("a fact that changed is noticed", arguments: [
        ("en", "half past five", "3:30 PM"), ("en", "quarter to five", "5:15"), ("en", "on Thursday", "on Friday"), ("en", "fifty dollars", "€50"),
        ("en", "0 7 7 0 0, 9 0 0 1 2 3", "07700 900132"), ("en", "before ten to eight", "before 8:10"), ("it", "milleottocento", "1.090"),
        ("it", "sei uova", "5 uova"), ("es", "las cuatro y media", "las 17:30"), ("fr", "quatre-vingt-douze places", "89 places"),
        ("fr", "sept heures et demie", "17h30"), ("de", "Viertel nach fünf", "fünf nach fünf"), ("de", "dreiundsechzig", "36"),
    ])
    func changed(language: String, said: String, reply: String) {
        let result = compare(said, reply, language)
        #expect(!result.lost.isEmpty || !result.added.isEmpty)
    }

    @Test("a number read out in groups is named whole, so what hides phone numbers knows it for one")
    func wholeNumber() {
        #expect(compare("call me on 612 345 678 at noon", "call me on 612 345 687 at noon", "en").lost == ["612 345 678"])
    }

    @Test("what was taken back, idioms and words with a second meaning are not missed", arguments: [
        ("en", "at five, no wait, at six", "at 6"), ("en", "at five, at five thirty", "at 5:30"), ("en", "thanks a million", "thanks a lot"),
        ("en", "you may come, one second", "you can come"), ("it", "alle cinque, no scusa, alle sei", "alle 18"), ("it", "sei pronto?", "pronto?"),
        ("it", "mille grazie", "grazie"), ("es", "en mi cuarto", "en mi habitación"), ("fr", "un ordinateur neuf", "un nouvel ordinateur"),
        ("de", "auf den Preis achten", "den Preis beachten"),
    ])
    func notMissed(language: String, said: String, reply: String) {
        let result = compare(said, reply, language)
        #expect(result.lost.isEmpty && result.added.isEmpty, "lost \(result.lost), added \(result.added)")
    }

    @Test("a translation keeps its numbers, and a language whose words can't be read is judged by its digits alone")
    func acrossLanguages() {
        #expect(compare("alle otto meno un quarto", "at a quarter to eight", "it", "en").lost.isEmpty)
        #expect(compare("half past five", "alle 15:30", "en", "it").lost == ["half past five"])
        let japanese = compare("at 5:30 for 1,250 people and three dogs", "5時30分に1,250人と犬三匹", "en", "ja")
        #expect(japanese.lost.isEmpty && japanese.added.isEmpty)
        #expect(compare("Room 412", "421号室", "en", "ja").lost == ["412"])
    }

    @Test("every number to 1,300 reads back from the system's own words", arguments: ["en", "it", "es", "fr", "de"])
    func spelledNumbers(language: String) throws {
        let speller = NumberFormatter()
        speller.numberStyle = .spellOut
        speller.locale = Locale(identifier: language)
        for number in Array(0...1300) + [2026, 12_500, 43_210, 200_350, 1_200_000] {
            let words = try #require(speller.string(from: NSNumber(value: number))).replacingOccurrences(of: "\u{AD}", with: "")
            #expect(StatedFacts(in: "x \(words) x", language: language).readings.contains(.number(Double(number))), "\(words)")
        }
    }
}
