import Foundation
import Testing
@testable import ParolaCore

@Suite("Transcript translation")
struct TranscriptTranslationTests {

    private func translation(_ segments: [Int: String], into language: String = "en") -> TranscriptTranslation {
        TranscriptTranslation(
            targetLanguage: language,
            segments: segments,
            createdAt: Date(timeIntervalSince1970: 1_700_000_000),
            provider: "mock"
        )
    }

    private func transcript() -> Transcript {
        Transcript(
            segments: [TranscriptSegment(id: 0, start: 0, end: 1, text: "Ciao mondo")],
            language: "it",
            modelName: "tiny"
        )
    }

    @Test("a second language keeps the first; the same language again replaces it")
    func oneTranslationPerLanguage() {
        let english = translation([0: "Hello world"])
        let french = translation([0: "Bonjour le monde"], into: "fr")
        let englishAgain = translation([0: "Hello, world"])
        var transcript = transcript()

        transcript.showTranslation(english)
        transcript.showTranslation(french)
        #expect(transcript.translation == french)
        #expect(transcript.otherTranslations == [english])
        #expect(transcript.translation(into: "en") == english)

        transcript.showTranslation(englishAgain)
        #expect(transcript.translation == englishAgain)
        #expect(transcript.otherTranslations == [french])
        #expect(transcript.translations.map(\.targetLanguage) == ["en", "fr"])
    }

    @Test("removing the shown translation shows the one shown before it")
    func removeShowsThePreviousOne() {
        let english = translation([0: "Hello world"])
        let french = translation([0: "Bonjour le monde"], into: "fr")
        let german = translation([0: "Hallo Welt"], into: "de")
        var transcript = transcript()
        transcript.showTranslation(english)
        transcript.showTranslation(french)
        transcript.showTranslation(german)

        #expect(transcript.removeShownTranslation() == german)
        #expect(transcript.translation == french)
        #expect(transcript.otherTranslations == [english])
        transcript.removeShownTranslation()
        transcript.removeShownTranslation()
        #expect(transcript.translation == nil)
        #expect(transcript.otherTranslations == nil)
    }

    @Test("a transcript keeping translations in several languages round-trips; one with a single translation writes as before")
    func severalLanguagesRoundTrip() throws {
        var transcript = transcript()
        transcript.showTranslation(translation([0: "Hello world"]))
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let single = try #require(String(data: encoder.encode(transcript), encoding: .utf8))
        #expect(!single.contains("otherTranslations"))

        transcript.showTranslation(translation([0: "Bonjour le monde"], into: "fr"))
        let decoded = try decoder.decode(Transcript.self, from: encoder.encode(transcript))
        #expect(decoded == transcript)
        #expect(decoded.otherTranslations?.first?.targetLanguage == "en")
    }

    @Test("a translated transcript round-trips through JSON")
    func roundTrip() throws {
        var transcript = Transcript(
            segments: [
                TranscriptSegment(id: 0, start: 0, end: 1, text: "Ciao mondo"),
                TranscriptSegment(id: 1, start: 1, end: 2, text: "Come stai?"),
            ],
            language: "it",
            modelName: "tiny"
        )
        transcript.translation = translation([0: "Hello world", 1: "How are you?"])

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded = try decoder.decode(Transcript.self, from: encoder.encode(transcript))

        #expect(decoded == transcript)
        #expect(decoded.translation?.targetLanguage == "en")
        #expect(decoded.translation?.segments[1] == "How are you?")
        #expect(decoded.translation?.provider == "mock")
    }

    @Test("a transcript written before translations still decodes")
    func legacyDecodes() throws {
        let url = try #require(Bundle.module.url(forResource: "transcript-legacy", withExtension: "json"))
        let decoded = try JSONDecoder().decode(Transcript.self, from: Data(contentsOf: url))

        #expect(decoded.translation == nil)
        #expect(decoded.segments.count == 1)
    }

    @Test("an untranslated transcript writes no translation key")
    func noKeyWhenAbsent() throws {
        let transcript = Transcript(
            segments: [TranscriptSegment(id: 0, start: 0, end: 1, text: "hi")],
            language: "en",
            modelName: "tiny"
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let json = try #require(String(data: encoder.encode(transcript), encoding: .utf8))

        #expect(!json.contains("translation"))
    }
}
