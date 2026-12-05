import Foundation
import ParolaCore

/// An edit by voice as History keeps it: the spoken instruction and the text it replaced, empty when it wrote new text at the cursor.
public struct DictationEdit: Codable, Sendable, Equatable {
    public var instruction: String
    public var original: String

    public init(instruction: String, original: String) {
        self.instruction = instruction
        self.original = original
    }

    /// `result` trimmed, with the whitespace that led and trailed `original` put back, so an indented or newline-ended selection keeps its shape.
    public static func result(_ result: String, shapedLike original: String) -> String {
        let core = result.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !core.isEmpty else { return "" }
        let leading = original.prefix { $0.isWhitespace }
        let rest = original.dropFirst(leading.count)
        let trailing = rest.reversed().prefix { $0.isWhitespace }
        return String(leading) + core + String(trailing.reversed())
    }
}

/// What an edit asks a model: an instruction applied to the selected text, or, with nothing selected, new text written from the instruction.
public struct DictationEditRequest: Sendable, Equatable {
    public let instruction: String
    public let selection: String?
    public let prompt: Prompt

    private static let replyRule = "Reply with the resulting text only: no introduction, no quotes around it, no notes."

    /// A spoken instruction. A blank selection counts as nothing selected.
    public init(instruction: String, selection: String?) {
        let trimmed = instruction.trimmingCharacters(in: .whitespacesAndNewlines)
        let selected = selection.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
        self.instruction = trimmed
        self.selection = selected
        if selected != nil {
            self.prompt = Prompt(
                name: trimmed,
                instructions: """
                You edit text for the user. Apply this instruction to the text in the input: "\(trimmed)". \
                Keep the text's language and formatting unless the instruction asks to change them. \(Self.replyRule)
                """
            )
        } else {
            self.prompt = Prompt(
                name: trimmed,
                instructions: """
                You write text the user will paste where they are typing. Write what their message asks for, \
                in the language of the message unless it asks for another. \(Self.replyRule)
                """,
                useSystemInstructions: false
            )
        }
    }

    /// A saved prompt run on the selected text.
    public init(prompt saved: Prompt, selection: String) {
        self.instruction = saved.name
        self.selection = selection
        var prompt = saved
        prompt.instructions = saved.instructions + "\n\n" + Self.replyRule
        prompt.useSystemInstructions = true
        self.prompt = prompt
    }

    public var isWriting: Bool { selection == nil }

    /// What the model reads: the selection, or the instruction itself when there is nothing to edit.
    public var input: String { selection ?? instruction }

    /// Whether the instructions and the input fit the model's window, and the edited text fits its answer.
    public func fits(_ budget: TokenBudget) -> Bool {
        let message = PromptRunner.buildUserMessage(for: prompt, text: input)
        guard budget.estimate(prompt.instructions) + budget.estimate(message) <= budget.tokens else { return false }
        guard let selection else { return true }
        return budget.estimate(selection) <= budget.answerTokens
    }

    /// The model the edit runs on: the clean-up's own when the request fits it, else the online service the user chose for clean-up when that one fits; nil when neither does.
    public func model(
        preferred: LanguageModelProviderChoice,
        cloud: LanguageModelProviderChoice?,
        budget: (LanguageModelProviderChoice) -> TokenBudget
    ) -> LanguageModelProviderChoice? {
        if fits(budget(preferred)) { return preferred }
        if let cloud, cloud != preferred, cloud.isRemote, fits(budget(cloud)) { return cloud }
        return nil
    }
}
