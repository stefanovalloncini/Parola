import Foundation

public enum PromptRunner {
    public static func run(
        _ prompt: Prompt,
        on text: String,
        model: any LanguageModel,
        features: FeatureSet = .resolve()
    ) async throws -> String {
        try features.require(.ai)
        let envelope = buildUserMessage(for: prompt, text: text)
        return try await model.respond(to: envelope)
    }

    /// Runs `prompt` over the transcript's `promptText`, speaker labels kept. A transcript too long for
    /// `budget` is sent window by window, each small enough for the answer `answer` expects (the prompt's
    /// own by default), and the answers are joined in order.
    public static func run(
        _ prompt: Prompt,
        on transcript: Transcript,
        model: any LanguageModel,
        budget: TokenBudget,
        answer: AnswerLength? = nil,
        features: FeatureSet = .resolve()
    ) async throws -> String {
        try features.require(.ai)
        let windows = await TranscriptWindows.split(
            transcript,
            budget: budget,
            instructions: prompt.instructions,
            answer: answer ?? prompt.answerLength,
            line: promptLine(for:),
            render: { buildUserMessage(for: prompt, text: $0.promptText) }
        )
        guard windows.count > 1 else {
            return try await model.respond(to: windows[0].text)
        }
        var answers: [String] = []
        for window in windows {
            answers.append(try await model.respond(to: window.text).trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return answers.filter { !$0.isEmpty }.joined(separator: "\n\n")
    }

    /// Runs `prompt` over the transcript on a model `makeModel` sets up with the instructions it is given.
    /// A meeting too long for one call gives a follow-up email for each window; a second run makes them one, and they stay
    /// as they are when it can't.
    public static func run(
        _ prompt: Prompt,
        on transcript: Transcript,
        budget: TokenBudget,
        features: FeatureSet = .resolve(),
        makeModel: @Sendable (_ instructions: String) async throws -> any LanguageModel
    ) async throws -> String {
        let model = try await makeModel(prompt.instructions)
        let reply = try await run(prompt, on: transcript, model: model, budget: budget, features: features)
        guard prompt.id == Prompt.followUpEmailID, EmailDraft.subjectLineCount(in: reply) > 1 else { return reply }
        let merge = Prompt.followUpEmailMerge
        do {
            let merged = try await run(merge, on: reply, model: makeModel(merge.instructions), features: features)
            return merged.allSatisfy(\.isWhitespace) ? reply : merged
        } catch {
            try Task.checkCancellation()
            return reply
        }
    }

    /// The user turn for `text`. The prompt's instructions travel once, as the model's own
    /// instructions, so this carries only the input, marked as such unless the prompt answers it directly.
    public static func buildUserMessage(for prompt: Prompt, text: String) -> String {
        prompt.useSystemInstructions ? "Input:\n\(text)" : text
    }

    /// A segment's share of `promptText`, counted as if it opened a new speaker's turn.
    private static func promptLine(for segment: TranscriptSegment) -> String? {
        let body = segment.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty else { return nil }
        guard let speaker = segment.speaker?.trimmingCharacters(in: .whitespacesAndNewlines), !speaker.isEmpty else {
            return body + "\n"
        }
        return "\(speaker): \(body)\n"
    }
}
