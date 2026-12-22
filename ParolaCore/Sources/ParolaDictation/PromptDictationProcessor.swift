import Foundation
import ParolaCore

/// Reads the frontmost app, and its browser URL when a rule for that app needs one.
public protocol DictationTargetReader: Sendable {
    func currentTarget(workflows: [String: [DictationWorkflow]]) async -> DictationTarget?
}

struct NoTargetReader: DictationTargetReader {
    func currentTarget(workflows: [String: [DictationWorkflow]]) async -> DictationTarget? { nil }
}

public struct PromptDictationProcessor: TextPostProcessor {
    public let defaultPrompt: Prompt?
    public let workflows: [String: [DictationWorkflow]]
    public let triggerPrompts: [Prompt]
    public var contextProvider: DictationContextProvider?
    public let contextConfig: DictationContextConfig
    public let contextBudget: TokenBudget?
    public let language: String?
    public let targetReader: any DictationTargetReader
    public let cleanupTimeout: Duration
    public let cleanupClock: any Clock<Duration>
    public let cleanupRunner: @Sendable (Prompt, String) async throws -> String?
    public let promptLookup: @Sendable (String) -> Prompt?
    /// Whether spoken commands like "new line" become punctuation. Nil keeps each style's default: on with a clean-up, off on Voice.
    public let spokenPunctuation: Bool?
    /// Expanded around the clean-up, which gets a mark in place of each: what a snippet inserts is never rewritten.
    public var snippets: SnippetExpander?
    public var target: DictationTarget?
    public private(set) var isBound = false
    public var scopedContext: (@Sendable (Int32) -> DictationContextProvider)?

    public init(
        defaultPrompt: Prompt?,
        workflows: [String: [DictationWorkflow]] = [:],
        triggerPrompts: [Prompt] = [],
        contextProvider: DictationContextProvider? = nil,
        contextConfig: DictationContextConfig = DictationContextConfig(),
        contextBudget: TokenBudget? = nil,
        language: String? = nil,
        targetReader: (any DictationTargetReader)? = nil,
        cleanupTimeout: Duration = .seconds(20),
        cleanupClock: any Clock<Duration> = ContinuousClock(),
        spokenPunctuation: Bool? = nil,
        promptLookup: (@Sendable (String) -> Prompt?)? = nil,
        cleanupRunner: (@Sendable (Prompt, String) async throws -> String?)? = nil
    ) {
        self.defaultPrompt = defaultPrompt
        self.workflows = workflows
        self.triggerPrompts = triggerPrompts
        self.contextProvider = contextProvider
        self.contextConfig = contextConfig
        self.contextBudget = contextBudget
        self.language = language
        self.targetReader = targetReader ?? NoTargetReader()
        self.cleanupTimeout = cleanupTimeout
        self.cleanupClock = cleanupClock
        self.spokenPunctuation = spokenPunctuation
        self.promptLookup = promptLookup ?? Self.builtInPrompt
        self.cleanupRunner = cleanupRunner ?? Self.onDeviceCleanup
    }

    public func targeting(_ target: DictationTarget?) -> PromptDictationProcessor {
        var copy = self
        copy.target = target
        copy.isBound = true
        if contextProvider != nil, let target, let scopedContext {
            copy.contextProvider = scopedContext(target.processID)
        }
        return copy
    }

    private static let builtInPrompt: @Sendable (String) -> Prompt? = { id in
        UUID(uuidString: id).flatMap { uuid in Prompt.builtIns.first { $0.id == uuid } }
    }

    private static let onDeviceCleanup: @Sendable (Prompt, String) async throws -> String? = { prompt, input in
        let model = try await LanguageModelFactory.makeOnDevice(instructions: prompt.instructions)
        return try await PromptRunner.run(prompt, on: input, model: model)
    }

    /// Spoken-punctuation and capitalization cleanup that feeds the LLM. The promptless "Voice" path gets at most the spoken punctuation.
    public static func rewritten(_ text: String, language: String?, spokenPunctuation: Bool = true) -> String {
        let punctuated = spokenPunctuation ? VoiceCommands.applyTo(text, language: language) : text
        return SentenceCapitalizer.applyTo(PronounCapitalizer.applyTo(punctuated, language: language))
    }

    /// The clean-up prompt the style for `target` runs, before any trigger word: nil when that style is Voice.
    public func stylePrompt(for target: DictationTarget?) -> Prompt? {
        stylePrompt(for: resolvedWorkflow(for: target))
    }

    private func resolvedWorkflow(for target: DictationTarget?) -> ResolvedWorkflow {
        let lookup = promptLookup
        return DictationWorkflowMap.resolve(
            in: workflows, bundleID: target?.bundleID, url: target?.url,
            promptExists: { $0 == DictationModePreset.voiceID || lookup($0) != nil }
        )
    }

    private func stylePrompt(for resolved: ResolvedWorkflow) -> Prompt? {
        guard let id = resolved.promptID else { return defaultPrompt }
        return id == DictationModePreset.voiceID ? nil : promptLookup(id)
    }

    public func process(_ text: String) async -> String {
        await processReporting(text).text
    }

    /// Runs the style's clean-up, if it has one. On failure the rewritten text comes back as spoken, with the reason.
    public func processReporting(_ text: String) async -> ProcessedText {
        let frontmost: DictationTarget?
        if isBound {
            frontmost = target
        } else {
            frontmost = await targetReader.currentTarget(workflows: workflows)
        }
        let resolved = resolvedWorkflow(for: frontmost)
        let basePrompt = stylePrompt(for: resolved)
        let language = resolved.language ?? language
        let marked = await snippets?.marking(text) ?? MarkedSnippets(text: text)

        let detector = TriggerWordDetector()
        let triggered = detector.detect(marked.text, against: triggerPrompts)
        let triggerMatch = triggered.flatMap { match in
            triggerPrompts.first(where: { $0.id == match.promptID }).map { (prompt: $0, cleaned: match.cleanedText) }
        }

        func filled(_ text: String, cleanedUp: Bool = false, failure: DictationCleanupFailure? = nil) -> ProcessedText {
            guard !marked.isEmpty else { return ProcessedText(text: text, cleanedUp: cleanedUp, cleanupFailure: failure) }
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return ProcessedText(text: marked.filled(trimmed), cleanedUp: cleanedUp, cleanupFailure: failure, holdsSnippets: true)
        }

        let prompt: Prompt? = triggerMatch?.prompt ?? basePrompt
        guard let prompt else {
            return filled(spokenPunctuation == true ? VoiceCommands.applyTo(marked.text, language: language) : marked.text)
        }
        // Just the trigger word and nothing else: there is no content to clean up, and
        // an LLM handed empty input replies with chatter that would get inserted.
        if let match = triggerMatch,
           match.cleaned.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return ProcessedText(text: "")
        }
        // An assistant is asked about a snippet's text, so it reads it; a clean-up only gets the marks.
        let answers = !prompt.useSystemInstructions
        let spoken = triggerMatch?.cleaned ?? marked.text
        let words = answers ? spoken : MarkedSnippets.droppingStops(in: spoken)
        let input = Self.rewritten(words, language: language, spokenPunctuation: spokenPunctuation ?? true)
        if !answers, !marked.isEmpty, !MarkedSnippets.holdsWords(input) { return filled(input) }
        let (sent, end) = answers ? (marked.filled(input), "") : MarkedSnippets.splittingEnd(of: input)
        let context = await gatheredContext(leavingOut: answers ? MarkedSnippets(text: "") : marked)
        let situated = contextualizing(answers ? prompt : MarkedSnippets.prompt(prompt, for: sent), with: frontmost?.appName, context: context, input: sent)
        let runner = cleanupRunner
        let result = await AsyncTimeout.run(cleanupTimeout, clock: cleanupClock) { () async -> Result<String?, any Error> in
            do { return .success(try await runner(situated, sent)) } catch { return .failure(error) }
        }
        switch result {
        case nil:
            return filled(input, failure: Task.isCancelled ? nil : .timedOut)
        case .success(let cleaned)?:
            let trimmed = cleaned?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if trimmed.isEmpty { return filled(input, failure: .emptyReply) }
            if answers { return ProcessedText(text: trimmed, cleanedUp: true) }
            if !marked.isEmpty, !MarkedSnippets.areKept(from: sent, in: trimmed) { return filled(input, failure: .snippetNotKept) }
            return filled(MarkedSnippets.joining(trimmed, end: end), cleanedUp: true)
        case .failure(let error)?:
            return filled(input, failure: Task.isCancelled ? nil : Self.failure(for: error))
        }
    }

    private static func failure(for error: any Error) -> DictationCleanupFailure {
        switch error {
        case let failure as DictationCleanupFailure: failure
        case is LanguageModelFactory.Failure: .modelUnavailable
        case is ReplyCutOff: .replyCutOff
        default: .serviceFailed(service: nil)
        }
    }

    /// The context the settings allow, less the clipboard or the selection a snippet of this take puts in: the model never sees a snippet's text.
    private func gatheredContext(leavingOut marked: MarkedSnippets) async -> DictationContext {
        var config = contextConfig
        if marked.holdsClipboard { config.clipboardEnabled = false }
        if marked.holdsSelection { config.selectionEnabled = false }
        guard let contextProvider, !config.isAllDisabled else { return .empty }
        return await contextProvider.gather(config, timeout: .milliseconds(1500))
    }

    /// Adds the app line and the context block to the instructions. The block is cut to what the budget leaves after the instructions and `input`, so a long selection can't push the cleanup past the model's window.
    public func contextualizing(_ prompt: Prompt, with appName: String?, context: DictationContext, input: String = "") -> Prompt {
        guard prompt.useSystemInstructions else { return prompt }
        let appLine = appName.flatMap { $0.isEmpty ? nil : "Context: the user is dictating into \($0)." }
        func instructions(with context: DictationContext) -> String? {
            let block = context.promptBlock()
            let prefixLines = [appLine, block.isEmpty ? nil : block].compactMap { $0 }
            return prefixLines.isEmpty ? nil : prefixLines.joined(separator: "\n\n") + "\n\n" + prompt.instructions
        }
        var kept = context
        if !context.isEmpty {
            let budget = contextBudget ?? .onDevice
            let sent = budget.estimate(PromptRunner.buildUserMessage(for: prompt, text: input))
            kept = context.shrunk { budget.estimate(instructions(with: $0) ?? prompt.instructions) + sent <= budget.tokens }
        }
        guard let situated = instructions(with: kept) else { return prompt }
        var copy = prompt
        copy.instructions = situated
        return copy
    }
}
