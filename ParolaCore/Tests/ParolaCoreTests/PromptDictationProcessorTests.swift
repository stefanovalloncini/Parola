import Foundation
import Testing
@testable import ParolaCore
@testable import ParolaDictation

@Suite("Prompt dictation processor")
struct PromptDictationProcessorTests {
    private func makeProcessor(language: String?) -> PromptDictationProcessor {
        PromptDictationProcessor(defaultPrompt: nil, language: language)
    }

    @Test("voice mode returns the transcript verbatim")
    func voiceModeVerbatim() async {
        let out = await makeProcessor(language: "it").process("compra i libri punto")
        #expect(out == "compra i libri punto")
        let en = await makeProcessor(language: "en").process("check example.com and i said period")
        #expect(en == "check example.com and i said period")
        let auto = await makeProcessor(language: nil).process("il punto \u{00E8} questo")
        #expect(auto == "il punto \u{00E8} questo")
    }

    @Test("the rewrite step gates commands and pronouns by language")
    func rewriteStepLanguageGating() {
        #expect(PromptDictationProcessor.rewritten("compra i libri", language: "it") == "Compra i libri")
        #expect(PromptDictationProcessor.rewritten("i said period", language: "en") == "I said.")
        #expect(PromptDictationProcessor.rewritten("hello period", language: nil) == "Hello period")
    }

    @Test("a trigger-word-only utterance inserts nothing")
    func triggerOnlyUtteranceInsertsNothing() async {
        var assistant = Prompt(name: "Assistant", instructions: "rewrite")
        assistant.triggerWords = ["ehi parola"]
        let proc = PromptDictationProcessor(
            defaultPrompt: nil,
            triggerPrompts: [assistant],
            language: "it",
            cleanupRunner: { _, _ in "CHATTER" }
        )
        let out = await proc.process("ehi parola")
        #expect(out == "", "no content after the trigger word means nothing to clean up or insert")
    }

    @Test("a wedged cleanup model can't hold the utterance past the timeout")
    func cleanupTimeoutFallsBackToInput() async {
        let proc = PromptDictationProcessor(
            defaultPrompt: Prompt(name: "Cleanup", instructions: "c"),
            language: "en",
            cleanupTimeout: .milliseconds(50),
            cleanupRunner: { _, _ in
                await withCheckedContinuation { continuation in
                    DispatchQueue.global().asyncAfter(deadline: .now() + 5) {
                        continuation.resume(returning: ())
                    }
                }
                return "LATE"
            }
        )
        let out = await proc.process("hello there")
        #expect(out == "Hello there", "the rewritten input wins when the model misses the deadline")
    }

    private actor Spy {
        private(set) var prompts: [Prompt] = []
        private(set) var inputs: [String] = []
        private(set) var reads = 0
        func record(_ prompt: Prompt, _ input: String) { prompts.append(prompt); inputs.append(input) }
        func read() { reads += 1 }
    }

    private struct FixedReader: DictationTargetReader {
        let target: DictationTarget?
        let spy: Spy
        func currentTarget(workflows: [String: [DictationWorkflow]]) async -> DictationTarget? {
            await spy.read()
            return target
        }
    }

    private let mail = Prompt(name: "Mail", instructions: "m")
    private let gmail = Prompt(name: "Gmail", instructions: "g")
    private let fallback = Prompt(name: "Default", instructions: "d")

    private func run(
        workflows: [String: [DictationWorkflow]],
        target: DictationTarget?,
        viaReader: Bool = false,
        language: String? = nil,
        text: String = "hello there"
    ) async -> (prompt: Prompt?, input: String?, reads: Int) {
        let spy = Spy()
        let table = [mail.id.uuidString: mail, gmail.id.uuidString: gmail]
        var proc = PromptDictationProcessor(
            defaultPrompt: fallback,
            workflows: workflows,
            language: language,
            targetReader: FixedReader(target: viaReader ? target : nil, spy: spy),
            promptLookup: { table[$0] },
            cleanupRunner: { prompt, input in
                await spy.record(prompt, input)
                return nil
            }
        )
        if !viaReader { proc = proc.targeting(target) }
        _ = await proc.process(text)
        return (await spy.prompts.first, await spy.inputs.first, await spy.reads)
    }

    @Test("the app row prompt wins over the global one")
    func appRowPrompt() async {
        let out = await run(workflows: ["com.mail": [DictationWorkflow(promptID: mail.id.uuidString)]], target: DictationTarget(processID: 1, bundleID: "com.mail"))
        #expect(out.prompt?.id == mail.id)
    }

    @Test("an app with no row uses the global prompt")
    func noRow() async {
        let out = await run(workflows: ["com.mail": [DictationWorkflow(promptID: mail.id.uuidString)]], target: DictationTarget(processID: 1, bundleID: "com.other"))
        #expect(out.prompt?.id == fallback.id)
    }

    @Test("a nil target bundle uses the global prompt")
    func nilBundle() async {
        let out = await run(workflows: ["com.mail": [DictationWorkflow(promptID: mail.id.uuidString)]], target: DictationTarget(processID: 1))
        #expect(out.prompt?.id == fallback.id)
    }

    @Test("a matching URL rule wins over the app row and a mismatch falls back to it")
    func urlRuleOverAppRow() async {
        let rows = [
            DictationWorkflow(promptID: mail.id.uuidString),
            DictationWorkflow(promptID: gmail.id.uuidString, urlPattern: "gmail.com"),
        ]
        let hit = await run(workflows: ["com.chrome": rows], target: DictationTarget(processID: 1, bundleID: "com.chrome", url: URL(string: "https://mail.gmail.com/")))
        #expect(hit.prompt?.id == gmail.id)
        let miss = await run(workflows: ["com.chrome": rows], target: DictationTarget(processID: 1, bundleID: "com.chrome", url: URL(string: "https://news.ycombinator.com")))
        #expect(miss.prompt?.id == mail.id)
        let none = await run(workflows: ["com.chrome": rows], target: DictationTarget(processID: 1, bundleID: "com.chrome"))
        #expect(none.prompt?.id == mail.id)
    }

    @Test("a URL rule that leaves the prompt unset follows the app row")
    func partialURLRuleKeepsAppPrompt() async {
        let rows = [
            DictationWorkflow(promptID: mail.id.uuidString),
            DictationWorkflow(language: "it", urlPattern: "gmail.com"),
        ]
        let out = await run(workflows: ["com.chrome": rows], target: DictationTarget(processID: 1, bundleID: "com.chrome", url: URL(string: "https://mail.gmail.com/")))
        #expect(out.prompt?.id == mail.id)
    }

    @Test("the resolved language drives the rewrite step")
    func resolvedLanguageRewrites() async {
        let rows = [DictationWorkflow(language: "it")]
        let out = await run(workflows: ["com.mail": rows], target: DictationTarget(processID: 1, bundleID: "com.mail"), language: "en", text: "compra i libri")
        #expect(out.input == "Compra i libri")
    }

    @Test("without a bound target the frontmost app is read once")
    func readsFrontmostWhenUnbound() async {
        let out = await run(
            workflows: ["com.mail": [DictationWorkflow(promptID: mail.id.uuidString)]],
            target: DictationTarget(processID: 1, bundleID: "com.mail"),
            viaReader: true
        )
        #expect(out.prompt?.id == mail.id)
        #expect(out.reads == 1)
    }

    @Test("a stale prompt id on a URL rule inherits the app row's prompt")
    func stalePromptInheritsAppRow() async {
        let rows = [
            DictationWorkflow(promptID: mail.id.uuidString),
            DictationWorkflow(promptID: "not-a-prompt", urlPattern: "gmail.com"),
        ]
        let out = await run(workflows: ["com.chrome": rows], target: DictationTarget(processID: 1, bundleID: "com.chrome", url: URL(string: "https://mail.gmail.com/")))
        #expect(out.prompt?.id == mail.id)
    }

    @Test("a stale prompt id on an app row alone uses the global prompt")
    func stalePromptOnAppRow() async {
        let out = await run(workflows: ["com.mail": [DictationWorkflow(promptID: "not-a-prompt")]], target: DictationTarget(processID: 1, bundleID: "com.mail"))
        #expect(out.prompt?.id == fallback.id)
    }

    @Test("the global language reaches the rewrite step when no row sets one")
    func globalLanguageRewrites() async {
        let out = await run(workflows: ["com.mail": [DictationWorkflow(promptID: mail.id.uuidString)]], target: DictationTarget(processID: 1, bundleID: "com.mail"), language: "en", text: "i said period")
        #expect(out.input == "I said.")
    }

    @Test("a take bound to no app resolves every field to the global settings and never reads the frontmost app")
    func boundToNoApp() async {
        let spy = Spy()
        let table = [mail.id.uuidString: mail]
        let proc = PromptDictationProcessor(
            defaultPrompt: fallback,
            workflows: ["com.mail": [DictationWorkflow(promptID: mail.id.uuidString, language: "it")]],
            language: "en",
            targetReader: FixedReader(target: DictationTarget(processID: 1, bundleID: "com.mail"), spy: spy),
            promptLookup: { table[$0] },
            cleanupRunner: { prompt, input in
                await spy.record(prompt, input)
                return nil
            }
        ).targeting(nil)
        _ = await proc.process("i said period")
        #expect(await spy.prompts.first?.id == fallback.id)
        #expect(await spy.inputs.first == "I said.")
        #expect(await spy.reads == 0)
    }

    @Test("a bound target never reads the frontmost app")
    func boundTargetSkipsReader() async {
        let out = await run(workflows: [:], target: DictationTarget(processID: 1, bundleID: "com.mail"))
        #expect(out.reads == 0)
    }

    private func contextProc() -> PromptDictationProcessor {
        PromptDictationProcessor(defaultPrompt: nil)
    }

    @Test("contextualizing prepends present context blocks to a system-instruction prompt")
    func contextualizingInjectsContext() {
        let prompt = Prompt(name: "Cleanup", instructions: "Fix the grammar.")
        let context = DictationContext(selection: "Acme Corp", clipboard: "kubectl", screen: nil)
        let situated = contextProc().contextualizing(prompt, with: "Mail", context: context)
        #expect(situated.instructions.contains("Context: the user is dictating into Mail."))
        #expect(situated.instructions.contains("<CURRENTLY_SELECTED_TEXT>Acme Corp</CURRENTLY_SELECTED_TEXT>"))
        #expect(situated.instructions.contains("<CLIPBOARD_CONTEXT>kubectl</CLIPBOARD_CONTEXT>"))
        #expect(situated.instructions.contains("<CURRENT_WINDOW_CONTEXT>") == false)
        #expect(situated.instructions.hasSuffix("Fix the grammar."))
    }

    @Test("a context block that would overflow a 4,096-token window is cut to fit: screen text first, then the clipboard, never the selection or the instructions")
    func contextFitsTheModelsWindow() {
        let budget = TokenBudget(contextTokens: 4096, answerTokens: 1024, counting: .onDevice)
        let processor = PromptDictationProcessor(defaultPrompt: nil, contextBudget: budget)
        let prompt = Prompt(name: "Cleanup", instructions: "Fix the grammar.")
        let selection = String(repeating: "选", count: DictationContextProvider.selectionCap)
        let clipboard = String(repeating: "贴", count: DictationContextProvider.clipboardCap)
        let screen = String(repeating: "屏", count: DictationContextProvider.screenCap)
        let input = "今天下午三点开会"

        let situated = processor.contextualizing(
            prompt, with: "Mail", context: DictationContext(selection: selection, clipboard: clipboard, screen: screen), input: input
        )

        #expect(budget.estimate(situated.instructions) + budget.estimate(input) <= budget.tokens)
        #expect(situated.instructions.contains("<CURRENTLY_SELECTED_TEXT>\(selection)</CURRENTLY_SELECTED_TEXT>"))
        #expect(situated.instructions.contains("<CLIPBOARD_CONTEXT>"))
        #expect(!situated.instructions.contains(clipboard))
        #expect(!situated.instructions.contains("<CURRENT_WINDOW_CONTEXT>"))
        #expect(situated.instructions.contains("Context: the user is dictating into Mail."))
        #expect(situated.instructions.hasSuffix("Fix the grammar."))
    }

    @Test("contextualizing leaves a verbatim (non-system-instruction) prompt untouched")
    func contextualizingSkipsRawPrompt() {
        var prompt = Prompt(name: "Raw", instructions: "verbatim")
        prompt.useSystemInstructions = false
        let context = DictationContext(selection: "Acme Corp", clipboard: nil, screen: nil)
        let situated = contextProc().contextualizing(prompt, with: "Mail", context: context)
        #expect(situated.instructions == "verbatim")
    }

    @Test("contextualizing with empty context and no app name leaves the instructions unchanged")
    func contextualizingEmptyContext() {
        let prompt = Prompt(name: "Cleanup", instructions: "Fix it.")
        let situated = contextProc().contextualizing(prompt, with: nil, context: .empty)
        #expect(situated.instructions == "Fix it.")
    }
}
