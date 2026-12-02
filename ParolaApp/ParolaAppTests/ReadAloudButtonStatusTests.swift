import Foundation
import ParolaCore
import Testing
@testable import Parola

@MainActor
@Suite("Read Aloud button states")
struct ReadAloudButtonStatusTests {
    private func resolve(
        _ state: ReadAloudController.State,
        readsThis: Bool = true,
        blocked: ReadAloudController.BlockedReason? = nil,
        hasContent: Bool = true
    ) -> ReadAloudButtonStatus {
        ReadAloudButtonStatus.resolve(state: state, readsThis: readsThis, blocked: blocked, hasContent: hasContent)
    }

    @Test("reading pauses, paused and waiting resume, preparing does nothing, failed retries, otherwise start")
    func stateTable() {
        #expect(resolve(.reading).action == .pause)
        #expect(resolve(.reading).symbol == "speaker.wave.2.bubble.fill")
        #expect(resolve(.paused(.user)).action == .resume)
        #expect(resolve(.paused(.take)).symbol == "speaker.wave.2.bubble.fill")
        #expect(resolve(.waiting(.slow)).action == .resume)
        #expect(resolve(.preparing).action == .none)
        #expect(resolve(.preparing).isEnabled == false)
        #expect(resolve(.failed("x")).action == .retry)
        #expect(resolve(.failed("x")).symbol == "speaker.wave.2.bubble")
        #expect(resolve(.idle).action == .start)
        #expect(resolve(.noVoice("fa")).action == .start)
        #expect(resolve(.idle).symbol == "speaker.wave.2.bubble")
    }

    @Test("another entry or source shows the idle button, replacing the current reading")
    func otherEntryStartsNew() {
        for state in [ReadAloudController.State.reading, .paused(.user), .preparing, .failed("x")] {
            let status = resolve(state, readsThis: false)
            #expect(status.action == .start)
            #expect(status.titleKey == "Read aloud")
        }
    }

    @Test("a take, dictation or captions disable reading but not pause")
    func blockingDisables() {
        for blocked in [ReadAloudController.BlockedReason.take, .dictation, .captions] {
            #expect(resolve(.idle, blocked: blocked).isEnabled == false)
            #expect(resolve(.idle, blocked: blocked).blockedMessage == blocked.message)
            #expect(resolve(.paused(.take), blocked: blocked).isEnabled == false)
            #expect(resolve(.failed("x"), blocked: blocked).isEnabled == false)
            #expect(resolve(.reading, blocked: blocked).isEnabled)
            #expect(resolve(.reading, blocked: blocked).blockedMessage == nil)
        }
    }

    @Test("nothing to read leaves the start button off")
    func noContent() {
        #expect(resolve(.idle, hasContent: false).isEnabled == false)
        #expect(resolve(.idle, hasContent: true).isEnabled)
    }

    @Test("labels and the blocked reasons read in English and Italian")
    func localized() throws {
        let path = try #require(Bundle.main.path(forResource: "it", ofType: "lproj"))
        let italian = try #require(Bundle(path: path))
        let keys: [(String, String)] = [
            ("Pause reading", "Metti in pausa la lettura"),
            ("Resume reading", "Riprendi la lettura"),
            ("Preparing…", "Preparazione…"),
            ("Try again", "Riprova"),
            ("Read aloud", "Leggi ad alta voce"),
            ("Reading waits until the recording ends.", "La lettura attende la fine della registrazione."),
            ("Reading waits until dictation ends.", "La lettura attende la fine della dettatura."),
            ("Reading waits until live captions stop.", "La lettura attende la fine dei sottotitoli in tempo reale."),
            ("Read from Current Segment", "Leggi dal segmento corrente"),
            ("Read Aloud from Here", "Leggi ad alta voce da qui"),
            ("Read Translation (%@)", "Leggi la traduzione (%@)"),
            ("Couldn't open the audio output.", "Impossibile aprire l'uscita audio."),
        ]
        for (key, expected) in keys {
            #expect(italian.localizedString(forKey: key, value: "MISSING", table: nil) == expected, "Italian for \(key)")
        }
    }

    @Test("a language name inside a sentence is lowercase in Italian, Spanish and French and capitalised in English and German")
    func midSentenceLanguageName() {
        #expect(LanguageDisplay.midSentenceName(for: "it", locale: Locale(identifier: "it_IT")) == "italiano")
        #expect(LanguageDisplay.midSentenceName(for: "fr", locale: Locale(identifier: "it_IT")) == "francese")
        #expect(LanguageDisplay.midSentenceName(for: "unknown", locale: Locale(identifier: "it_IT")) == nil)
        #expect(LanguageDisplay.midSentenceName(for: "it", locale: Locale(identifier: "en_US")) == "Italian")
        #expect(LanguageDisplay.midSentenceName(for: "it", locale: Locale(identifier: "es_ES")) == "italiano")
        #expect(LanguageDisplay.midSentenceName(for: "it", locale: Locale(identifier: "fr_FR")) == "italien")
        #expect(LanguageDisplay.midSentenceName(for: "it", locale: Locale(identifier: "de_DE")) == "Italienisch")
    }

    @Test("the blocked messages are the controller's own strings")
    func blockedMessages() {
        #expect(ReadAloudController.BlockedReason.take.message == "Reading waits until the recording ends.")
        #expect(ReadAloudController.BlockedReason.dictation.message == "Reading waits until dictation ends.")
        #expect(ReadAloudController.BlockedReason.captions.message == "Reading waits until live captions stop.")
    }
}
