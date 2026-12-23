import Foundation
import Testing
@testable import ParolaCore
@testable import ParolaDictation

@Suite("A style that fits the app")
struct DictationFitsAppTests {
    private func styleName(
        _ bundleID: String?, _ url: String? = nil, workflows: [String: [DictationWorkflow]] = [:], canCleanUp: Bool = true
    ) -> String? {
        var processor = PromptDictationProcessor(defaultPrompt: nil, workflows: workflows)
        processor.fitsApp = true
        processor.canCleanUp = canCleanUp
        return processor.stylePrompt(for: DictationTarget(processID: 1, bundleID: bundleID, url: url.flatMap(URL.init(string:))))?.name
    }

    @Test("chats get Message and mail gets Email; every other app and page gets Voice")
    func kinds() {
        #expect(styleName("com.tinyspeck.slackmacgap") == "Casual")
        #expect(styleName("com.apple.mail") == "Professional tone")
        #expect(styleName("COM.apple.Mail") == "Professional tone")
        for id in ["com.apple.Notes", "com.apple.iWork.Pages", "com.apple.Terminal", "com.apple.dt.Xcode", "com.example.Unknown"] {
            #expect(styleName(id) == nil, "\(id)")
        }
        #expect(styleName(nil) == nil)

        let safari = "com.apple.Safari"
        #expect(styleName(safari, "https://mail.google.com/mail/u/0/") == "Professional tone")
        #expect(styleName(safari, "https://discord.com/channels/1/2") == "Casual")
        #expect(styleName(safari, "https://discord.com/download") == nil)
        #expect(styleName(safari, "https://docs.google.com/document/d/1") == nil)
        #expect(styleName(safari, "https://notslack.com/app.slack.com") == nil)
        #expect(styleName(safari) == nil)
    }

    @Test("a row or a site's rule set by hand wins, Voice included, and one that sets no style doesn't")
    func handSetWins() {
        let safari = "com.apple.Safari", mail = "com.apple.mail"
        let concise = Prompt.builtIns.first { $0.name == "Concise" }?.id.uuidString
        let workflows = [
            mail: [DictationWorkflow(promptID: DictationModePreset.voiceID)],
            safari: [DictationWorkflow(promptID: concise, urlPattern: "mail.google.com")],
            "com.apple.MobileSMS": [DictationWorkflow(language: "it")],
        ]
        #expect(styleName(mail, workflows: workflows) == nil)
        #expect(styleName(safari, "https://mail.google.com/mail/", workflows: workflows) == "Concise")
        #expect(styleName("com.apple.MobileSMS", workflows: workflows) == "Casual")

        let row = [mail: [DictationWorkflow(promptID: DictationModePreset.fitsAppID)]]
        let processor = PromptDictationProcessor(defaultPrompt: nil, workflows: row)
        #expect(processor.stylePrompt(for: DictationTarget(processID: 1, bundleID: mail))?.name == "Professional tone")
    }

    @Test("with no model to clean up, the words go in as Voice gives them and nothing is said to have failed")
    func noModelIsVoice() async {
        #expect(styleName("com.apple.mail", canCleanUp: false) == nil)

        var processor = PromptDictationProcessor(defaultPrompt: nil, cleanupRunner: { _, _ in throw DictationCleanupFailure.modelUnavailable })
        processor.fitsApp = true
        let result = await processor.targeting(DictationTarget(processID: 1, bundleID: "com.apple.mail")).processReporting("ok see you then")
        #expect(result == ProcessedText(text: "ok see you then"))
    }
}
