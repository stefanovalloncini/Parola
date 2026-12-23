import Foundation
import Testing
@testable import ParolaCore

@Suite("A prompt's answer from a transcript")
struct PromptAnswerTests {
    private struct Refused: Error {}

    /// A model for each set of instructions, giving its replies in turn; nil refuses.
    private actor Models {
        private var replies: [String?]
        private(set) var instructions: [String] = []
        init(_ replies: [String?]) { self.replies = replies }
        func reply(to instructions: String) throws -> String {
            self.instructions.append(instructions)
            guard let reply = replies.count > 1 ? replies.removeFirst() : replies[0] else { throw Refused() }
            return reply
        }
    }

    private struct Model: LanguageModel {
        let instructions: String
        let models: Models
        func respond(history: [ChatTurn]) async throws -> String { try await models.reply(to: instructions) }
    }

    private func answer(_ name: String, to text: String, language: String = "en", replies: [String?]) async throws -> (PromptRunner.Answer, [String]) {
        let transcript = Transcript(segments: [TranscriptSegment(id: 0, start: 0, end: 5, text: text)], language: language, modelName: "test")
        let models = Models(replies)
        let prompt = try #require(Prompt.builtIns.first { $0.name == name })
        let answer = try await PromptRunner.answer(prompt, on: transcript, budget: .onDevice, features: .all) { Model(instructions: $0, models: models) }
        return (answer, await models.instructions)
    }

    private let said = "The bus leaves at ten to seven, not at quarter past, and Marta pays eighty-five euros."

    @Test("a rewrite that states something new is asked for again, and shown with it when it stays")
    func unsaid() async throws {
        let right = "Departure is at ten to seven. Marta will pay eighty-five euros.", wrong = "Departure on 12 April is at 6:50."
        let (mended, asked) = try await answer("Professional tone", to: said, replies: [wrong, right])
        #expect(mended == .init(text: right))
        #expect(asked.count == 2 && asked[1].contains("\"12 April\""))
        #expect(try await answer("Professional tone", to: said, replies: [wrong]).0 == .init(text: wrong, unsaid: ["12 April"]))
        #expect(try await answer("Professional tone", to: said, replies: [wrong, nil]).0 == .init(text: wrong, unsaid: ["12 April"]))
    }

    @Test("a prompt that sums up is asked once, whatever it says")
    func otherPrompts() async throws {
        let (answer, asked) = try await answer("Bullet points", to: said, replies: ["- 12 April"])
        #expect(answer == .init(text: "- 12 April"))
        #expect(asked.count == 1)
    }

    @Test("a rewording is told the transcript's language, and a tidying is not: a meeting can be in two")
    func language() async throws {
        let german = "Die Leute kommen am neunundzwanzigsten um Viertel vor acht, aber nur zu dritt."
        #expect(try await answer("Paraphrase", to: german, language: "de", replies: [german]).1.first?.hasSuffix("in other words, in German.") == true)
        #expect(try await answer("Professional tone", to: german, language: "de", replies: [german]).1.first?.hasSuffix("professional German.") == true)
        #expect(try await answer("Cleanup", to: german, language: "de", replies: [german]).1.first?.contains("German") == false)
    }
}
