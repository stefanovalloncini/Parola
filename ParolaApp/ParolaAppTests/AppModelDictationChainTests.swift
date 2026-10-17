import AppKit
import Foundation
import Testing
@testable import Parola
import ParolaCore
import ParolaDictation
import ParolaTestSupport

@MainActor
@Suite("AppModel dictation chain")
struct AppModelDictationChainTests {
    private func makeModel() -> AppModel {
        let model = AppModel(skipBootstrap: true, defaults: temporaryDefaults(), libraryURL: makeTempLibraryURL("dictation-chain"))
        model.dictationPerAppOverridesJSON = "{}"
        return model
    }

    @Test("the bundled tech-terms pack fixes a dictated phrase")
    func termPackReachesDictation() async throws {
        let model = makeModel()
        let pack = try #require(BundledTermPacks.load("tech-terms-en"))
        model.findReplaceRules = TermPackIO.merge(pack: pack, into: [])

        let out = await model.dictationPipelineConfiguration().postProcessor.process("the therapist tests the api on ios")

        #expect(out == "the therapist tests the API on iOS")
    }

    @Test("corrections run first, then find and replace, then snippets, which find and replace never rewrites")
    func chainOrder() async {
        let model = makeModel()
        model.correctionRules = [CorrectionRule(from: "teh", to: "the")]
        model.findReplaceRules = [FindReplaceRule(find: "the", replace: "THE", wholeWord: true)]
        model.snippets = [Snippet(trigger: "sig", replacement: "the end")]

        let out = await model.dictationPipelineConfiguration().postProcessor.process("teh cat sig")

        #expect(out == "THE cat the end")
    }

    @Test("a disabled or empty rule list leaves the text alone")
    func noRulesNoChange() async {
        let model = makeModel()
        model.findReplaceRules = [FindReplaceRule(find: "cat", replace: "dog", enabled: false)]

        let out = await model.dictationPipelineConfiguration().postProcessor.process("a cat\nsleeps")

        #expect(out == "a cat\nsleeps")
    }

    @Test("{{APP}} expands to the app the take was dictated into")
    func appPlaceholderFollowsTheTarget() async {
        let model = makeModel()
        model.snippets = [Snippet(trigger: "where", replacement: "typing in {{APP}}")]
        let bind = model.dictationPipelineConfiguration().bind

        let mail = await bind?(DictationTarget(processID: 1, bundleID: "com.mail", appName: "Mail")).postProcessor.process("where")
        let chat = await bind?(DictationTarget(processID: 2, bundleID: "com.chat", appName: "Chat")).postProcessor.process("where")

        #expect(mail == "typing in Mail")
        #expect(chat == "typing in Chat")
    }

    @Test("{{SELECTION}} asks for the take's own app and gets nothing from another one in front")
    func selectionIsScopedToTheTarget() {
        #expect(MacContextSource.accepts(owner: 5, target: 5))
        #expect(!MacContextSource.accepts(owner: 6, target: 5))
    }

    @Test("a URL rule's Paste wins over a Keystrokes app row, and unset follows the app")
    func insertionResolvesFieldByField() {
        let model = makeModel()
        model.setDictationOverrideInsertion(.keystroke, for: "com.chrome")
        model.addDictationURLRule(for: "com.chrome", pattern: "gmail.com")
        model.updateDictationURLRule(for: "com.chrome", at: 0) { $0.insertion = .paste }
        model.addDictationURLRule(for: "com.chrome", pattern: "docs.google.com")
        let bind = model.dictationPipelineConfiguration().bind

        let gmail = bind?(DictationTarget(processID: 1, bundleID: "com.chrome", url: URL(string: "https://mail.gmail.com/")))
        let docs = bind?(DictationTarget(processID: 1, bundleID: "com.chrome", url: URL(string: "https://docs.google.com/d/1")))
        let elsewhere = bind?(DictationTarget(processID: 1, bundleID: "com.chrome", url: URL(string: "https://example.com")))

        #expect((gmail?.inserter as? TargetedTextInserter)?.base is ClipboardPasteInserter)
        #expect((docs?.inserter as? TargetedTextInserter)?.base is KeystrokeTextInserter)
        #expect((elsewhere?.inserter as? TargetedTextInserter)?.base is KeystrokeTextInserter)
    }

    @Test("the recorder's language resolves from the same table")
    func languageResolvesFromTheSameTable() {
        let model = makeModel()
        model.setDictationOverrideLanguage("it", for: "com.chrome")
        model.addDictationURLRule(for: "com.chrome", pattern: "gmail.com")
        model.updateDictationURLRule(for: "com.chrome", at: 0) { $0.language = "de" }
        let workflows = model.dictationWorkflows()

        let gmail = DictationWorkflowMap.resolve(in: workflows, bundleID: "com.chrome", url: URL(string: "https://mail.gmail.com"))
        let other = DictationWorkflowMap.resolve(in: workflows, bundleID: "com.chrome", url: URL(string: "https://example.com"))

        #expect(gmail.language == "de")
        #expect(other.language == "it")
    }
}
