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
    public let language: String?
    public let targetReader: any DictationTargetReader
    public let cleanupTimeout: Duration
    public let cleanupRunner: @Sendable (Prompt, String) async -> String?
    public let promptLookup: @Sendable (String) -> Prompt?
    public var target: DictationTarget?
    public private(set) var isBound = false
    public var scopedContext: (@Sendable (Int32) -> DictationContextProvider)?

    public init(
        defaultPrompt: Prompt?,
        workflows: [String: [DictationWorkflow]] = [:],
        triggerPrompts: [Prompt] = [],
        contextProvider: DictationContextProvider? = nil,
        contextConfig: DictationContextConfig = DictationContextConfig(),
        language: String? = nil,
        targetReader: (any DictationTargetReader)? = nil,
        cleanupTimeout: Duration = .seconds(20),
        promptLookup: (@Sendable (String) -> Prompt?)? = nil,
        cleanupRunner: (@Sendable (Prompt, String) async -> String?)? = nil
    ) {
        self.defaultPrompt = defaultPrompt
        self.workflows = workflows
        self.triggerPrompts = triggerPrompts
        self.contextProvider = contextProvider
        self.contextConfig = contextConfig
        self.language = language
        self.targetReader = targetReader ?? NoTargetReader()
        self.cleanupTimeout = cleanupTimeout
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

    private static let onDeviceCleanup: @Sendable (Prompt, String) async -> String? = { prompt, input in
        guard let model = try? await LanguageModelFactory.makeOnDevice(instructions: prompt.instructions) else { return nil }
        return try? await PromptRunner.run(prompt, on: input, model: model)
    }

    /// Spoken-punctuation and capitalization cleanup that feeds the LLM. Never applied on
    /// the promptless "Voice" path, which inserts the transcript exactly as spoken.
    public static func rewritten(_ text: String, language: String?) -> String {
        SentenceCapitalizer.applyTo(PronounCapitalizer.applyTo(VoiceCommands.applyTo(text, language: language), language: language))
    }

    public func process(_ text: String) async -> String {
        let frontmost: DictationTarget?
        if isBound {
            frontmost = target
        } else {
            frontmost = await targetReader.currentTarget(workflows: workflows)
        }
        let lookup = promptLookup
        let resolved = DictationWorkflowMap.resolve(
            in: workflows, bundleID: frontmost?.bundleID, url: frontmost?.url, promptExists: { lookup($0) != nil }
        )
        let basePrompt = resolved.promptID.flatMap(promptLookup) ?? defaultPrompt
        let language = resolved.language ?? language

        let detector = TriggerWordDetector()
        let triggered = detector.detect(text, against: triggerPrompts)
        let triggerMatch = triggered.flatMap { match in
            triggerPrompts.first(where: { $0.id == match.promptID }).map { (prompt: $0, cleaned: match.cleanedText) }
        }

        let prompt: Prompt? = triggerMatch?.prompt ?? basePrompt
        guard let prompt else { return text }
        // Just the trigger word and nothing else: there is no content to clean up, and
        // an LLM handed empty input replies with chatter that would get inserted.
        if let match = triggerMatch,
           match.cleaned.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return ""
        }
        let input = Self.rewritten(triggerMatch?.cleaned ?? text, language: language)
        let context = await gatheredContext()
        let situated = contextualizing(prompt, with: frontmost?.appName, context: context)
        let runner = cleanupRunner
        let result = await AsyncTimeout.run(cleanupTimeout) { await runner(situated, input) }
        if let cleaned = result ?? nil {
            let trimmed = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return trimmed }
        }
        return input
    }

    private func gatheredContext() async -> DictationContext {
        guard let contextProvider, !contextConfig.isAllDisabled else { return .empty }
        return await contextProvider.gather(contextConfig, timeout: .milliseconds(1500))
    }

    public func contextualizing(_ prompt: Prompt, with appName: String?, context: DictationContext) -> Prompt {
        guard prompt.useSystemInstructions else { return prompt }
        var copy = prompt
        var prefixLines: [String] = []
        if let appName, !appName.isEmpty {
            prefixLines.append("Context: the user is dictating into \(appName).")
        }
        let block = context.promptBlock()
        if !block.isEmpty {
            prefixLines.append(block)
        }
        if prefixLines.isEmpty { return prompt }
        copy.instructions = prefixLines.joined(separator: "\n\n") + "\n\n" + prompt.instructions
        return copy
    }
}
