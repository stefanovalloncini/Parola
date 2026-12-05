import Foundation
import Testing
@testable import ParolaCore
@testable import ParolaDictation

@Suite("Dictation spoken punctuation and per-app Voice")
struct DictationSwitchesTests {
    private actor Inputs {
        private(set) var seen: [String] = []
        func record(_ input: String) { seen.append(input) }
    }

    private func voice(_ spokenPunctuation: Bool?, language: String? = "en") -> PromptDictationProcessor {
        PromptDictationProcessor(defaultPrompt: nil, language: language, spokenPunctuation: spokenPunctuation)
    }

    @Test("on the Voice style, spoken punctuation on turns new line into a line break")
    func voiceWithSpokenPunctuation() async {
        let english = await voice(true).process("hello new line world question mark")
        #expect(english == "hello\nworld?")
        let italian = await voice(true, language: "it").process("ciao a capo mondo")
        #expect(italian == "ciao\nmondo")
    }

    @Test("on the Voice style, spoken punctuation off or unset leaves the words")
    func voiceWithoutSpokenPunctuation() async {
        let off = await voice(false).process("hello new line world")
        #expect(off == "hello new line world")
        let unset = await voice(nil).process("hello new line world")
        #expect(unset == "hello new line world")
    }

    @Test("a clean-up style keeps spoken punctuation by default, and the switch turns it off")
    func cleanupStyle() async {
        let inputs = Inputs()
        func processor(_ spoken: Bool?) -> PromptDictationProcessor {
            PromptDictationProcessor(
                defaultPrompt: Prompt(name: "Email", instructions: "e"),
                language: "en",
                spokenPunctuation: spoken,
                cleanupRunner: { _, input in
                    await inputs.record(input)
                    return input
                }
            )
        }
        _ = await processor(nil).process("hello new line world")
        _ = await processor(true).process("hello new line world")
        _ = await processor(false).process("hello new line world")
        let seen = await inputs.seen
        #expect(seen == ["Hello\nWorld", "Hello\nWorld", "Hello new line world"])
    }

    @Test("the commands exist for English, Italian, Spanish, French and German, never for auto-detect")
    func supportedLanguages() {
        #expect(VoiceCommands.supports(language: "en"))
        #expect(VoiceCommands.supports(language: "it-IT"))
        #expect(VoiceCommands.supports(language: "de"))
        #expect(VoiceCommands.supports(language: "es-MX"))
        #expect(VoiceCommands.supports(language: "fr"))
        #expect(!VoiceCommands.supports(language: "pt"))
        #expect(!VoiceCommands.supports(language: nil))
    }

    @Test("an app set to Voice gets no clean-up even when the default style has one")
    func appOnVoice() async {
        let inputs = Inputs()
        let processor = PromptDictationProcessor(
            defaultPrompt: Prompt(name: "Email", instructions: "e"),
            workflows: ["com.mail": [DictationWorkflow(promptID: DictationModePreset.voiceID)]],
            language: "en",
            cleanupRunner: { _, input in
                await inputs.record(input)
                return "CLEANED"
            }
        ).targeting(DictationTarget(processID: 1, bundleID: "com.mail"))
        let out = await processor.process("hello there")
        #expect(out == "hello there")
        let seen = await inputs.seen
        #expect(seen.isEmpty)
        #expect(processor.stylePrompt(for: DictationTarget(processID: 1, bundleID: "com.mail")) == nil)
        #expect(processor.stylePrompt(for: DictationTarget(processID: 2, bundleID: "com.other"))?.name == "Email")
    }
}
