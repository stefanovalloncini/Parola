import Foundation
import Testing
@testable import ParolaCore

@Suite("Parakeet run hints")
struct ParakeetRunHintsTests {
    @Test("a pinned Latin-script language other than French runs with the English hint")
    func pinnedLatinLanguageRunsWithTheEnglishHint() {
        #expect(ParakeetTranscriber.scriptHint(for: "it")?.rawValue == "en")
        #expect(ParakeetTranscriber.scriptHint(for: "IT")?.rawValue == "en")
        #expect(ParakeetTranscriber.scriptHint(for: "pl")?.rawValue == "en")
        #expect(ParakeetTranscriber.scriptHint(for: "da")?.rawValue == "en")
    }

    @Test("French and non-Latin scripts keep their own hint; unknown and auto get none")
    func frenchAndNonLatinScriptsKeepTheirOwnHint() {
        #expect(ParakeetTranscriber.scriptHint(for: "fr")?.rawValue == "fr")
        #expect(ParakeetTranscriber.scriptHint(for: "uk")?.rawValue == "uk")
        #expect(ParakeetTranscriber.scriptHint(for: "ru")?.rawValue == "ru")
        #expect(ParakeetTranscriber.scriptHint(for: "el")?.rawValue == "el")
        #expect(ParakeetTranscriber.scriptHint(for: nil) == nil)
        #expect(ParakeetTranscriber.scriptHint(for: "ja") == nil)
    }
}
