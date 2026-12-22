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
        model.settings.dictationPerAppOverridesJSON = "{}"
        return model
    }

    @Test("the bundled tech-terms pack fixes a dictated phrase")
    func termPackReachesDictation() async throws {
        let model = makeModel()
        let pack = try #require(BundledTermPacks.load("tech-terms-en"))
        model.ruleLists.wordRules = TermPackIO.merge(pack: pack, into: [])

        let out = await model.dictationPipelineConfiguration().postProcessor.process("the therapist tests the api on ios")

        #expect(out == "the therapist tests the API on iOS")
    }

    @Test("the word list runs top to bottom, then snippets, which the word list never rewrites")
    func chainOrder() async {
        let model = makeModel()
        model.ruleLists.wordRules = [
            FindReplaceRule(find: "teh", replace: "the", wholeWord: true, appliesTo: .dictation),
            FindReplaceRule(find: "the", replace: "THE", wholeWord: true),
            FindReplaceRule(find: "cat", replace: "dog", appliesTo: .transcripts),
        ]
        model.ruleLists.snippets = [Snippet(trigger: "sig", replacement: "the end")]

        let out = await model.dictationPipelineConfiguration().postProcessor.process("teh cat sig")

        #expect(out == "THE cat the end")
    }

    @Test("a clean-up rewrites the words said and leaves the snippet as written")
    func cleanupLeavesSnippetsAlone() async {
        let pieces = DictationProcessorPieces(
            prompt: PromptDictationProcessor(defaultPrompt: Prompt(name: "Cleanup", instructions: "c"), cleanupRunner: { $1.uppercased() }),
            before: [],
            snippets: SnippetExpander(snippets: [Snippet(trigger: "my email", replacement: "anna@example.com")])
        )
        let out = await AppModel.dictationProcessor(for: nil, pieces: pieces).process("write to my email today")
        #expect(out == "WRITE TO anna@example.com TODAY")
    }

    @Test("a disabled or empty rule list leaves the text alone")
    func noRulesNoChange() async {
        let model = makeModel()
        model.ruleLists.wordRules = [FindReplaceRule(find: "cat", replace: "dog", enabled: false)]

        let out = await model.dictationPipelineConfiguration().postProcessor.process("a cat\nsleeps")

        #expect(out == "a cat\nsleeps")
    }

    @Test("{{APP}} expands to the app the take was dictated into")
    func appPlaceholderFollowsTheTarget() async {
        let model = makeModel()
        model.ruleLists.snippets = [Snippet(trigger: "where", replacement: "typing in {{APP}}")]
        let bind = model.dictationPipelineConfiguration().bind

        let mail = await bind?(DictationTarget(processID: 1, bundleID: "com.mail", appName: "Mail")).postProcessor.process("where")
        let chat = await bind?(DictationTarget(processID: 2, bundleID: "com.chat", appName: "Chat")).postProcessor.process("where")

        #expect(mail == "typing in Mail")
        #expect(chat == "typing in Chat")
    }

    @Test("the take's snippet expander reads the selection from its own app only")
    func selectionIsScopedToTheTarget() throws {
        let model = makeModel()
        model.ruleLists.snippets = [Snippet(trigger: "quote", replacement: "{{SELECTION}}")]
        let bind = try #require(model.dictationPipelineConfiguration().bind)

        let processor = try #require(bind(DictationTarget(processID: 5, bundleID: "com.mail", appName: "Mail")).postProcessor as? PromptDictationProcessor)
        let expander = try #require(processor.snippets)

        #expect((expander.selectionSource as? MacContextSource)?.targetProcessID == 5)
        #expect(MacContextSource.accepts(owner: 5, target: 5))
        #expect(!MacContextSource.accepts(owner: 6, target: 5))
    }

    @Test("a take outside any app has no selection source")
    func baseExpanderHasNoSelectionSource() {
        let model = makeModel()
        model.ruleLists.snippets = [Snippet(trigger: "quote", replacement: "{{SELECTION}}")]
        #expect(model.ruleLists.makeSnippetExpander().selectionSource == nil)
    }

    @Test("a stale prompt id shows as unset in the app row's picker binding")
    func stalePromptShowsUnset() {
        let model = makeModel()
        model.setDictationOverridePromptID("not-a-prompt", for: "com.mail")
        #expect(model.dictationOverridePromptID(for: "com.mail") == "")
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
