import Foundation
import Testing
@testable import ParolaCore
@testable import ParolaDictation

@Suite("Dictation mode preset")
struct DictationModePresetTests {
    @Test("built-in presets cover voice, message, email")
    func builtInCoverage() {
        let names = DictationModePreset.builtIns.map(\.name)
        #expect(names.contains("Voice"))
        #expect(names.contains("Message"))
        #expect(names.contains("Email"))
    }

    @Test("voice preset has no cleanup prompt")
    func voiceHasNoPrompt() {
        let voice = DictationModePreset.builtIns.first { $0.name == "Voice" }
        #expect(voice?.promptID == nil)
    }

    @Test("a style saved by the id it shared with a transcript's prompt keeps dictation's own text; a transcript gets the one that rewrites", arguments: [
        ("00000000-0000-0000-0000-000000000004", "Email", "Professional tone"), ("00000000-0000-0000-0000-000000000007", "Message", "Casual"),
        ("00000000-0000-0000-0000-000000000008", "Concise", "Concise"), ("00000000-0000-0000-0000-000000000012", "Paraphrase", "Paraphrase"),
    ])
    func savedStylesStay(id: String, style: String, transcript: String) {
        let processor = PromptDictationProcessor(defaultPrompt: nil, workflows: ["com.apple.mail": [DictationWorkflow(promptID: id)]])
        let run = processor.stylePrompt(for: DictationTarget(processID: 1, bundleID: "com.apple.mail"))
        #expect(run?.name == style)
        #expect(run?.promise == .everyFact)
        let offered = Prompt.selectionBuiltIns.first { $0.id.uuidString == id }
        #expect(offered?.name == transcript)
        #expect(offered?.promise == .nothingNew)
        #expect(run?.instructions != offered?.instructions)
    }

    @Test("Message and Email are saved by the ids they always had")
    func presetIDs() {
        let ids = Dictionary(uniqueKeysWithValues: DictationModePreset.builtIns.map { ($0.name, $0.promptID?.uuidString) })
        #expect(ids["Message"] == "00000000-0000-0000-0000-000000000007")
        #expect(ids["Email"] == "00000000-0000-0000-0000-000000000004")
    }

    @Test("ids are stable and unique")
    func uniqueIDs() {
        let ids = Set(DictationModePreset.builtIns.map(\.id))
        #expect(ids.count == DictationModePreset.builtIns.count)
    }
}
