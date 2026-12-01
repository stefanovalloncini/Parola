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

        let detector = TriggerWordDetector()
        let triggered = detector.detect(text, against: triggerPrompts)
        let triggerMatch = triggered.flatMap { match in
            triggerPrompts.first(where: { $0.id == match.promptID }).map { (prompt: $0, cleaned: match.cleanedText) }
        }

        let prompt: Prompt? = triggerMatch?.prompt ?? basePrompt
        guard let prompt else {
            return ProcessedText(text: spokenPunctuation == true ? VoiceCommands.applyTo(text, language: language) : text)
        }
        // Just the trigger word and nothing else: there is no content to clean up, and
        // an LLM handed empty input replies with chatter that would get inserted.
        if let match = triggerMatch,
           match.cleaned.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return ProcessedText(text: "")
        }
        let input = Self.rewritten(triggerMatch?.cleaned ?? text, language: language, spokenPunctuation: spokenPunctuation ?? true)
        let context = await gatheredContext()
        let situated = contextualizing(prompt, with: frontmost?.appName, context: context, input: input)
        let runner = cleanupRunner
        let result = await AsyncTimeout.run(cleanupTimeout, clock: cleanupClock) { () async -> Result<String?, any Error> in
            do { return .success(try await runner(situated, input)) } catch { return .failure(error) }
        }
        switch result {
        case nil:
            return ProcessedText(text: input, cleanupFailure: Task.isCancelled ? nil : .timedOut)
        case .success(let cleaned)?:
            let trimmed = cleaned?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return trimmed.isEmpty ? ProcessedText(text: input, cleanupFailure: .emptyReply) : ProcessedText(text: trimmed, cleanedUp: true)
        case .failure(let error)?:
            return ProcessedText(text: input, cleanupFailure: Task.isCancelled ? nil : Self.failure(for: error))
        }
    }

    private static func failure(for error: any Error) -> DictationCleanupFailure {
        switch error {
        case let failure as DictationCleanupFailure: failure
        case is LanguageModelFactory.Failure: .modelUnavailable
        default: .serviceFailed(service: nil)
        }
    }

    private func gatheredContext() async -> DictationContext {
        guard let contextProvider, !contextConfig.isAllDisabled else { return .empty }
        return await contextProvider.gather(contextConfig, timeout: .milliseconds(1500))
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
