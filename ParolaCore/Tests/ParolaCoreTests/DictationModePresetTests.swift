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

    @Test("message preset maps to the Casual built-in prompt")
    func messageMapsToCasual() {
        let message = DictationModePreset.builtIns.first { $0.name == "Message" }
        let casual = Prompt.builtIns.first { $0.name == "Casual" }
        #expect(message?.promptID == casual?.id)
    }

    @Test("Email saved for an app by the id it shared with Professional tone is still Email, and only a selection gets Professional tone")
    func emailKeepsItsID() {
        let saved = "00000000-0000-0000-0000-000000000004"
        #expect(DictationModePreset.builtIns.first { $0.name == "Email" }?.promptID?.uuidString == saved)
        let processor = PromptDictationProcessor(defaultPrompt: nil, workflows: ["com.apple.mail": [DictationWorkflow(promptID: saved)]])
        #expect(processor.stylePrompt(for: DictationTarget(processID: 1, bundleID: "com.apple.mail")) == .email)
        #expect(Prompt.dictationBuiltIns.filter { $0.id.uuidString == saved } == [.email])
        #expect(Prompt.selectionBuiltIns.first { $0.id.uuidString == saved }?.name == "Professional tone")
    }

    @Test("ids are stable and unique")
    func uniqueIDs() {
        let ids = Set(DictationModePreset.builtIns.map(\.id))
        #expect(ids.count == DictationModePreset.builtIns.count)
    }
}
