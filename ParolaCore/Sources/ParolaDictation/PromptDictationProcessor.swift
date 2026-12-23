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
    /// Set for a take that goes in in another language. It runs after the style and before the snippets go in.
    public var translation: DictationTranslation?
    /// Words that must come back from a clean-up as they are written, such as the names the Words list writes.
    public var names: [String] = []
    /// The default style is Fits the app, in place of `defaultPrompt`.
    public var fitsApp = false
    /// Off when no model can clean up: Fits the app then runs as Voice.
    public var canCleanUp = true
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
        style(for: resolvedWorkflow(for: target), in: target).prompt
    }

    private func resolvedWorkflow(for target: DictationTarget?) -> ResolvedWorkflow {
        let lookup = promptLookup
        return DictationWorkflowMap.resolve(
            in: workflows, bundleID: target?.bundleID, url: target?.url,
            promptExists: { $0 == DictationModePreset.voiceID || $0 == DictationModePreset.fitsAppID || lookup($0) != nil }
        )
    }

    private func style(for resolved: ResolvedWorkflow, in target: DictationTarget?) -> (prompt: Prompt?, isFitted: Bool) {
        guard let picked = resolved.promptID ?? (fitsApp ? DictationModePreset.fitsAppID : nil) else { return (defaultPrompt, false) }
        let isFitted = picked == DictationModePreset.fitsAppID
        if isFitted, !canCleanUp { return (nil, true) }
        let id = DictationModePreset.styleID(picked, bundleID: target?.bundleID, url: target?.url)
        return (id == DictationModePreset.voiceID ? nil : promptLookup(id), isFitted)
    }

    public func process(_ text: String) async -> String {
        await processReporting(text).text
    }

    /// Runs the style's clean-up, if it has one, then the translation. On failure the words come back as spoken, with the reason.
    public func processReporting(_ text: String) async -> ProcessedText {
        let frontmost: DictationTarget?
        if isBound {
            frontmost = target
        } else {
            frontmost = await targetReader.currentTarget(workflows: workflows)
        }
        let resolved = resolvedWorkflow(for: frontmost)
        let marked = await snippets?.marking(text) ?? MarkedSnippets(text: text)
        let picked = style(for: resolved, in: frontmost)
        let take = Take(
            marked: marked, app: frontmost, stylePrompt: picked.prompt, isFitted: picked.isFitted,
            rule: resolved.language, language: resolved.language ?? language
        )
        if let translation { return await translated(take, with: translation) }
        return await styled(take).filled(take.marked)
    }

    /// The words of one take and what decides how they are written.
    private struct Take {
        var marked: MarkedSnippets
        let app: DictationTarget?
        let stylePrompt: Prompt?
        /// Fits the app picked the prompt, so a Mac with no model gets Voice instead of a failure.
        let isFitted: Bool
        /// The language a rule for the app or the site sets.
        let rule: String?
        let language: String?
    }

    /// What a take's words came to, with a mark for each snippet unless an assistant read them.
    private struct Written {
        var text: String
        /// What goes in when a later step fails.
        var spoken: String
        var cleanedUp = false
        var failure: DictationCleanupFailure?
        var holdsMarks = true
        var styleID: String?

        init(spoken: String, failure: DictationCleanupFailure? = nil) {
            self.text = spoken
            self.spoken = spoken
            self.failure = failure
        }

        func cleaned(_ text: String, by prompt: Prompt, holdsMarks: Bool = true) -> Written {
            var copy = self
            copy.text = text
            copy.cleanedUp = true
            copy.styleID = prompt.id.uuidString
            copy.holdsMarks = holdsMarks
            return copy
        }

        func leftAsSpoken(_ reason: DictationTranslationFailure) -> Written {
            Written(spoken: spoken, failure: .notTranslated(reason))
        }

        /// The same words in the other language, or as spoken unless every one of them came back.
        func translated(
            by translate: @escaping DictationTranslation.Translate, for translation: DictationTranslation, from source: String,
            within limit: Duration, clock: any Clock<Duration>
        ) async -> Written {
            guard MarkedSnippets.holdsLetters(text),
                  !translation.isInTarget(MarkedSnippets.withoutMarks(text), ratherThan: source) else { return self }
            let kept = MarkedSnippets.marking(translation.kept, in: text)
            let result = await AsyncTimeout.run(limit, clock: clock) { () async -> Result<String?, any Error> in
                do {
                    return .success(try await DictationTranslation.whole(kept.text, from: source, to: translation.target, with: translate))
                } catch {
                    return .failure(error)
                }
            }
            if Task.isCancelled { return self }
            switch result {
            case .success(let whole?)?:
                var copy = self
                copy.text = kept.filled(whole)
                return copy
            case .failure(is DictationTranslation.NumbersChanged)?: return leftAsSpoken(.numbersNotKept)
            case .success(nil)?, .failure?: return leftAsSpoken(.incomplete)
            case nil: return leftAsSpoken(.timedOut)
            }
        }

        func filled(_ marked: MarkedSnippets) -> ProcessedText {
            guard holdsMarks, !marked.isEmpty else {
                return ProcessedText(text: text, cleanedUp: cleanedUp, cleanupFailure: failure, styleID: styleID)
            }
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return ProcessedText(
                text: marked.filled(trimmed), cleanedUp: cleanedUp, cleanupFailure: failure, holdsSnippets: true, styleID: styleID
            )
        }
    }

    /// The prompt a trigger word named, with the words after it, else the style's own prompt.
    private func prompt(for take: Take) -> (prompt: Prompt, spoken: String, isTriggered: Bool)? {
        if let match = TriggerWordDetector().detect(take.marked.text, against: triggerPrompts),
           let prompt = triggerPrompts.first(where: { $0.id == match.promptID }) {
            return (prompt, match.cleanedText, true)
        }
        return take.stylePrompt.map { ($0, take.marked.text, false) }
    }

    /// The take's words after its prompt, when one runs; with `translation` that prompt's model writes in the other language.
    private func styled(_ take: Take, for translation: DictationTranslation? = nil) async -> Written {
        let marked = take.marked, language = take.language
        let voice = Written(spoken: spokenPunctuation == true ? VoiceCommands.applyTo(marked.text, language: language) : marked.text)
        guard let (chosen, said, isTriggered) = prompt(for: take) else { return voice }
        // Just the trigger word and nothing else: there is no content to clean up, and
        // an LLM handed empty input replies with chatter that would get inserted.
        if isTriggered, said.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            var nothing = Written(spoken: "")
            nothing.holdsMarks = false
            return nothing
        }
        // An assistant is asked about a snippet's text, so it reads it; a clean-up only gets the marks.
        let answers = !chosen.useSystemInstructions
        let words = answers ? said : MarkedSnippets.droppingStops(in: said)
        let spoken = Self.rewritten(words, language: language, spokenPunctuation: spokenPunctuation ?? true)
        if !answers, !marked.isEmpty, !MarkedSnippets.holdsWords(spoken) { return Written(spoken: spoken) }
        let kept = MarkedSnippets.marking(answers ? [] : translation?.kept ?? [], in: spoken)
        let input = kept.text
        let (sent, end) = answers ? (marked.filled(input), "") : MarkedSnippets.splittingEnd(of: input)
        let spokenLanguage = StatedFacts.language(of: MarkedSnippets.withoutMarks(sent), expecting: language)
        let prompt = translation.map { chosen.writing(in: $0.targetName) } ?? chosen.naming(language: spokenLanguage)
        let promise = chosen.promise == .everyFact ? translation.map { .numbers(into: $0.target) } ?? .everyFact : chosen.promise
        let check = answers ? nil : ReplyCheck(of: sent, language: spokenLanguage, names: names, promise: promise)
        let context = await gatheredContext(leavingOut: answers ? MarkedSnippets(text: "") : marked)
        let situated = contextualizing(answers ? prompt : MarkedSnippets.prompt(prompt, for: sent), with: take.app?.appName, context: context, input: sent)
        let runner = cleanupRunner
        let result = await AsyncTimeout.run(cleanupTimeout, clock: cleanupClock) { () async -> Result<String?, any Error> in
            do {
                guard let check else { return .success(try await runner(situated, sent)) }
                return .success(try await check.reply(to: situated, from: runner))
            } catch {
                return .failure(error)
            }
        }
        switch result {
        case nil:
            return Written(spoken: spoken, failure: Task.isCancelled ? nil : .timedOut)
        case .success(let cleaned)?:
            let trimmed = cleaned?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if trimmed.isEmpty { return Written(spoken: spoken, failure: .emptyReply) }
            if answers { return Written(spoken: spoken).cleaned(trimmed, by: chosen, holdsMarks: false) }
            let holdsMarks = !marked.isEmpty || !kept.isEmpty
            if holdsMarks, !MarkedSnippets.areKept(from: sent, in: trimmed) { return Written(spoken: spoken, failure: .snippetNotKept) }
            let written = chosen.id == Prompt.professionalToneID ? EmailLayout.laidOut(trimmed) : trimmed
            return Written(spoken: spoken).cleaned(kept.filled(MarkedSnippets.joining(written, end: end)), by: chosen)
        case .failure(let error)?:
            let failure = Self.failure(for: error)
            if take.isFitted, !isTriggered, translation == nil, failure == .modelUnavailable || failure == .fallbackUnavailable { return voice }
            return Written(spoken: spoken, failure: Task.isCancelled ? nil : failure)
        }
    }

    /// The take in the language of `translation`. Whatever part of that fails, the words go in as spoken and whole.
    private func translated(_ take: Take, with translation: DictationTranslation) async -> ProcessedText {
        var take = take
        guard let words = translation.withoutOrders(take.marked.text) else { return Written(spoken: take.marked.text).filled(take.marked) }
        take.marked = take.marked.around(words)
        let said = MarkedSnippets.withoutMarks(prompt(for: take)?.spoken ?? words)
        guard let source = translation.source(of: said, ruled: take.rule) else { return await styled(take).filled(take.marked) }
        let missing: DictationTranslationFailure
        switch await translation.pair(source) {
        case .ready(let translate):
            return await styled(take).translated(by: translate, for: translation, from: source, within: cleanupTimeout, clock: cleanupClock)
                .filled(take.marked)
        case .notInstalled: missing = .languagesMissing(source: source, target: translation.target)
        case .unsupported: missing = .unsupported(source: source, target: translation.target)
        }
        guard prompt(for: take) != nil else { return await styled(take).leftAsSpoken(missing).filled(take.marked) }
        let written = await styled(take, for: translation)
        if Task.isCancelled { return written.filled(take.marked) }
        if let failure = written.failure { return written.leftAsSpoken(.init(failure, pair: missing)).filled(take.marked) }
        let isWhole = translation.isWhollyTranslated(MarkedSnippets.withoutMarks(written.text), from: source)
        return (isWhole ? written : written.leftAsSpoken(.incomplete)).filled(take.marked)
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

private extension Prompt {
    /// The same prompt with its answer in another language.
    func writing(in language: String) -> Prompt {
        var copy = self
        copy.instructions += "\n\nWrite the result in \(language), all of it, whatever language the input is in."
        return copy
    }
}
