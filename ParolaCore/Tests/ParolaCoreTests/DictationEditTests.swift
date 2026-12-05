import Foundation
import Testing
import ParolaCore
@testable import ParolaDictation

@Suite("Edit by voice")
struct DictationEditTests {
    private let cloud = LanguageModelProviderChoice.cloud(provider: .anthropic, model: "m")

    @Test("an instruction with a selection asks for that text edited; the selection is the input")
    func editPrompt() {
        let request = DictationEditRequest(instruction: "  shorter\n", selection: "A long sentence.")
        #expect(!request.isWriting)
        #expect(request.instruction == "shorter")
        #expect(request.input == "A long sentence.")
        #expect(request.prompt.instructions.contains("\"shorter\""))
        #expect(PromptRunner.buildUserMessage(for: request.prompt, text: request.input) == "Input:\nA long sentence.")
    }

    @Test("with nothing selected, or only blanks, the instruction itself asks for new text")
    func writePrompt() {
        for selection in [nil, "", "  \n"] as [String?] {
            let request = DictationEditRequest(instruction: "write a polite reply", selection: selection)
            #expect(request.isWriting)
            #expect(request.input == "write a polite reply")
            #expect(PromptRunner.buildUserMessage(for: request.prompt, text: request.input) == "write a polite reply")
        }
    }

    @Test("a saved prompt keeps its instructions, adds the reply rule and runs on the selection")
    func savedPrompt() {
        let saved = Prompt(name: "Formal", instructions: "Make it formal.", useSystemInstructions: false)
        let request = DictationEditRequest(prompt: saved, selection: "hey")
        #expect(request.instruction == "Formal")
        #expect(request.prompt.instructions.hasPrefix("Make it formal.\n\n"))
        #expect(PromptRunner.buildUserMessage(for: request.prompt, text: request.input) == "Input:\nhey")
    }

    @Test("on-device runs when it fits; when it doesn't, the clean-up's online service runs, else nothing does")
    func modelChoice() {
        let small = TokenBudget(tokens: 200, answerTokens: 100)
        let large = TokenBudget(tokens: 100_000, answerTokens: 4096)
        let budget: (LanguageModelProviderChoice) -> TokenBudget = { $0 == .onDevice ? small : large }

        let short = DictationEditRequest(instruction: "shorter", selection: "Hi there.")
        #expect(short.model(preferred: .onDevice, cloud: cloud, budget: budget) == .onDevice)

        let long = DictationEditRequest(instruction: "shorter", selection: String(repeating: "word ", count: 200))
        #expect(!long.fits(small))
        #expect(long.model(preferred: .onDevice, cloud: cloud, budget: budget) == cloud)
        #expect(long.model(preferred: .onDevice, cloud: nil, budget: budget) == nil)

        let local = LanguageModelProviderChoice.ollama(endpoint: URL(string: "http://localhost:11434")!, model: "m")
        #expect(long.model(preferred: .onDevice, cloud: local, budget: budget) == nil, "only an online service stands in")
    }

    @Test("a selection whose edit can't fit the answer doesn't fit, even when the input does")
    func answerShare() {
        let budget = TokenBudget(tokens: 10_000, answerTokens: 50)
        #expect(!DictationEditRequest(instruction: "fix", selection: String(repeating: "a", count: 400)).fits(budget))
        #expect(DictationEditRequest(instruction: String(repeating: "write ", count: 60), selection: nil).fits(budget))
    }

    @Test("History keeps an edit with its original, Copy Original takes the original, and an edit that changed nothing is not kept")
    func history() throws {
        let edit = DictationEdit(instruction: "shorter", original: "A long sentence.")
        var report = DictationTakeReport(
            endedAt: Date(timeIntervalSince1970: 0), duration: 2, target: nil, rawText: "shorter", finalText: "Short.",
            outcome: .inserted, details: DictationTakeDetails(), edit: edit
        )
        let record = try #require(DictationHistoryPolicy.record(for: report))
        #expect(record.edit == edit)
        #expect(record.originalText == "A long sentence.")

        let decoded = try JSONDecoder().decode(DictationRecord.self, from: JSONEncoder().encode(record))
        #expect(decoded.edit == edit)

        let written = DictationRecord(date: .now, duration: 1, rawText: "reply", finalText: "Hello", outcome: .inserted,
                                      edit: DictationEdit(instruction: "reply", original: ""))
        #expect(written.originalText == nil)

        report.outcome = .empty
        report.details.audioURL = URL(fileURLWithPath: "/tmp/a.m4a")
        #expect(DictationHistoryPolicy.record(for: report) == nil)
    }
}
