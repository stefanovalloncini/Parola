import Foundation
import Testing
@testable import ParolaCore
@testable import ParolaDictation

@Suite("Snippets around the clean-up")
struct SnippetCleanupTests {
    private actor Seen {
        private(set) var texts: [String] = []
        func add(_ text: String) { texts.append(text) }
    }

    private struct ClipboardContext: DictationContextSource {
        func currentSelection() async -> String? { nil }
        func clipboardContents() async -> String? { "IBAN IT60" }
        func windowOCR() async -> String? { nil }
    }

    private let snippets = [
        Snippet(trigger: "my email", replacement: "anna.b@example.com"),
        Snippet(trigger: "bank details", replacement: "{{CLIPBOARD}}"),
        Snippet(trigger: "my signature", replacement: "best,\n  anna  b.\n"),
    ]

    private func processor(
        prompt: Prompt? = Prompt(name: "Cleanup", instructions: "c"), spokenPunctuation: Bool? = nil, seen: Seen = Seen(),
        reply: @escaping @Sendable (String) -> String
    ) -> PromptDictationProcessor {
        var processor = PromptDictationProcessor(
            defaultPrompt: prompt,
            contextProvider: DictationContextProvider(source: ClipboardContext()),
            contextConfig: DictationContextConfig(clipboardEnabled: true),
            language: "en",
            spokenPunctuation: spokenPunctuation,
            cleanupRunner: { prompt, input in
                await seen.add(prompt.instructions + "\n" + input)
                return reply(input)
            }
        )
        processor.snippets = SnippetExpander(snippets: snippets, clipboard: StubClipboard(value: "IBAN IT60"))
        return processor
    }

    @Test("a clean-up that rewrites every word it gets leaves the snippets as written, and never sees them")
    func snippetsGoInAsWritten() async {
        let seen = Seen()
        let result = await processor(seen: seen) { String($0.map { $0.isLetter ? "x" : $0 }) }
            .processReporting("write to my email with the bank details. My signature.")

        #expect(result.textToInsert == "xxxxx xx anna.b@example.com xxxx xxx IBAN IT60. best,\n  anna  b.\n")
        #expect(result.cleanedUp)
        let sent = await seen.texts.joined()
        for text in ["anna", "IBAN", "best,"] { #expect(!sent.contains(text), "\(text)") }
    }

    @Test("an assistant reads the snippet it is asked about, and its answer goes in alone")
    func assistantReadsTheSnippet() async {
        let seen = Seen()
        let assistant = Prompt(name: "Assistant", instructions: "a", useSystemInstructions: false)
        let result = await processor(prompt: assistant, seen: seen) { _ in "An account in Italy." }.processReporting("what are the bank details")

        #expect(result.textToInsert == "An account in Italy.")
        #expect(await seen.texts.joined().contains("IBAN IT60"))
    }

    @Test("a mark lost, repeated or changed in the reply leaves the words as spoken and says so", arguments: [
        "Write to me", "Write to {{1}}, that is {{1}}", "Write to {1}", "Write to {{1}} and {{2}}",
    ])
    func marksNotKept(reply: String) async {
        let result = await processor { _ in reply }.processReporting("write to my email please")
        #expect(result.text == "Write to anna.b@example.com please")
        #expect(result.cleanupFailure == .snippetNotKept)
        #expect(!result.cleanedUp)
    }

    @Test("a take that is only a trigger never reaches the model")
    func triggerAlone() async {
        let seen = Seen()
        let result = await processor(seen: seen) { _ in "CHATTER" }.processReporting("My signature.")
        #expect(result.textToInsert == "best,\n  anna  b.\n")
        #expect(result.cleanupFailure == nil)
        #expect(await seen.texts.isEmpty)
    }

    @Test("with no clean-up, spoken punctuation changes the words said and not the snippet")
    func spokenPunctuationSkipsSnippets() async {
        var processor = processor(prompt: nil, spokenPunctuation: true) { $0 }
        processor.snippets = SnippetExpander(snippets: [Snippet(trigger: "my note", replacement: "a  trial period ends")])
        #expect(await processor.process("my note tomorrow period") == "a  trial period ends tomorrow.")
    }
}
