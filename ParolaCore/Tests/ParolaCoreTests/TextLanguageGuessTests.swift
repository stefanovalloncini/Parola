import Foundation
import Testing
@testable import ParolaCore

@Suite("Text language guess")
struct TextLanguageGuessTests {
    @Test("guesses Italian from an Italian paragraph")
    func italian() {
        let text = "Buongiorno a tutti, oggi parliamo della distinta base e dei componenti ordinati al magazzino."
        #expect(TextLanguageGuess.dominantLanguage(of: text) == "it")
    }

    @Test("guesses English from an English paragraph")
    func english() {
        #expect(TextLanguageGuess.dominantLanguage(of: "Ask not what your country can do for you, ask what you can do for your country.") == "en")
    }

    @Test("returns nil for empty or numeric text")
    func nothingToGuess() {
        #expect(TextLanguageGuess.dominantLanguage(of: "") == nil)
        #expect(TextLanguageGuess.dominantLanguage(of: "12 34 56") == nil)
    }

    @Test("a meeting is in the language of most of it, not of its first lines")
    func segmentsAreSampledThroughout() {
        func lines(_ text: String, _ count: Int) -> [TranscriptSegment] {
            (0..<count).map { TranscriptSegment(id: $0, start: Double($0), end: Double($0) + 1, text: text) }
        }
        let english = "Good morning everyone, thank you for joining the call today."
        let italian = "Allora, parliamo della distinta base e dei componenti ordinati al magazzino."
        #expect(TextLanguageGuess.dominantLanguage(of: lines(english, 80) + lines(italian, 600)) == "it")
        #expect(TextLanguageGuess.dominantLanguage(of: lines(italian, 2) + lines(english, 60)) == "en", "two lines of greeting don't decide")
        #expect(TextLanguageGuess.dominantLanguage(of: lines(italian, 2)) == "it")
        #expect(TextLanguageGuess.dominantLanguage(of: [TranscriptSegment]()) == nil)
    }
}
