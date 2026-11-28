import Testing
@testable import parola

@Suite("transcribe --translate-to")
struct TranslateToFlagTests {
    @Test("--translate-to takes a language and leaves Whisper's --translate off")
    func takesTheLanguage() throws {
        let command = try Transcribe.parse(["clip.wav", "--translate-to", "it"])
        #expect(command.translateTo == "it")
        #expect(!command.translate)
    }

    @Test("--translate alone still asks Whisper for English, with no second text")
    func translateAloneIsWhisper() throws {
        let command = try Transcribe.parse(["clip.wav", "--translate"])
        #expect(command.translate)
        #expect(command.translateTo == nil)
    }

    @Test("a blank language, or --translate beside it, is refused before anything runs")
    func refusesWhatCantRun() {
        #expect(throws: (any Error).self) { try Transcribe.parse(["clip.wav", "--translate-to", "  "]) }
        #expect(throws: (any Error).self) { try Transcribe.parse(["clip.wav", "--translate", "--translate-to", "it"]) }
    }
}
