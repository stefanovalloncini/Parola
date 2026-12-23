import AppKit
import Foundation
import ParolaCore
import ParolaDictation

/// What a question asked by voice reads and calls on the rest of the app, each an existing member of `AppModel`.
@MainActor
protocol SpokenQuestionHost: AnyObject {
    // MARK: - Dictation
    var dictationController: DictationController { get }
    func copyDictationText(_ text: String)
    // MARK: - Ask Library
    var askLibrary: AskLibraryModel { get }
    func openAskLibrary(_ scope: AskLibraryModel.ScopeChoice?)
    // MARK: - Windows
    var openSceneWindowAction: ((String) -> Void)? { get }
    func bringMainWindowForward(activate: () -> Void)
    // MARK: - AI
    var aiUnavailableReason: String? { get }
    var allowsRemoteAIServices: Bool { get }
    var aiServicesRevision: Int { get }
    func refreshAIAvailability()
    func isAIAvailable(for task: LanguageModelTask) -> Bool
    func resolvedLanguageModelChoice(for task: LanguageModelTask) -> LanguageModelProviderChoice
    func tokenBudget(for task: LanguageModelTask) -> TokenBudget
    func makeLanguageModel(for task: LanguageModelTask, instructions: String?) async throws -> any LanguageModel
}

extension AppModel: SpokenQuestionHost {}

/// A question asked by voice and its answer on the dictation pill: about the text selected in the app in front, else over the whole library.
/// Ask Library writes every answer, so what leaves the pill is still there.
@MainActor
@Observable
final class SpokenQuestionController {
    struct Card: Equatable, Identifiable {
        enum Ending: Equatable {
            case answered(String)
            /// Nothing to answer from.
            case nothing(String)
            case failed(String, canTryAgain: Bool)

            var words: String {
                switch self {
                case .answered(let words), .nothing(let words), .failed(let words, _): words
                }
            }
        }

        let id = UUID()
        let question: String
        /// The selected text the question is about; nil for one about the library.
        fileprivate(set) var selection: String?
        /// Its turn in Ask Library, once it is asked.
        fileprivate(set) var turnID: AskLibraryModel.Turn.ID?
        fileprivate(set) var ending: Ending?
    }

    /// What the pill shows, kept while the pill fades out.
    private(set) var card: Card?
    private(set) var isUp = false
    /// The question being answered. It ends after the answer's last change here.
    @ObservationIgnored private(set) var run: Task<Void, Never>?
    /// The turn `run` waits for.
    @ObservationIgnored private var writing: AskLibraryModel.Turn.ID?
    @ObservationIgnored private var leaving: Task<Void, Never>?
    @ObservationIgnored private var pointerIsOver = false
    @ObservationIgnored private weak var host: (any SpokenQuestionHost)?
    /// What the app with this process has selected.
    @ObservationIgnored var readSelection: @Sendable (Int32) async -> EditSelection = { await EditSelectionReader.forQuestion(in: $0).read() }
    @ObservationIgnored var activate: @MainActor () -> Void = { NSApp.activate(ignoringOtherApps: true) }

    func connect(to host: any SpokenQuestionHost) {
        precondition(self.host == nil, "questions by voice connect to their host once")
        self.host = host
    }

    // MARK: - The take

    /// A press marked as a question: no audio kept, nothing typed, no History record. What it heard comes to `heard` with the word list's spellings.
    func takeConfiguration(_ configuration: DictationPipelineConfiguration, words: FindReplacePostProcessor) -> DictationPipelineConfiguration {
        host?.refreshAIAvailability()
        var configuration = configuration
        configuration.keepsAudio = false
        let finished: @Sendable (DictationTakeReport) async -> Void = { [weak self] in await self?.takeFinished($0) }
        configuration.bind = { [weak self] target in
            let land: @MainActor @Sendable (String) -> Void = { [weak self] in self?.heard($0, in: target) }
            return DictationTakeBinding(postProcessor: words, inserter: InAppTextInserter(land: land), finished: finished)
        }
        return configuration
    }

    private func takeFinished(_ report: DictationTakeReport) {
        host?.dictationController.questionTakeFinished(report)
    }

    /// Asks what a take heard, in place of a question still being answered. The pill shows it unless another take is listening by now.
    func heard(_ question: String, in target: DictationTarget?) {
        guard let host else { return }
        stopWriting()
        leaving?.cancel()
        let asked = Card(question: question)
        isUp = host.dictationController.state != .listening
        card = isUp ? asked : nil
        run = Task {
            let selected = await selection(in: target)
            guard !Task.isCancelled else { return }
            change(asked.id) { $0.selection = selected }
            await answer(question, about: selected, on: asked.id)
        }
    }

    // MARK: - The answer

    /// A password field, and an app that can't say what it has selected, count as nothing selected.
    private func selection(in target: DictationTarget?) async -> String? {
        guard let target, !target.isSecure, case .text(let text) = await readSelection(target.processID),
              !text.allSatisfy(\.isWhitespace) else { return nil }
        return text
    }

    /// Selected text goes to the model picked for dictation clean-up, as an edit by voice's does, and never to the one for library questions.
    private func answer(_ question: String, about selection: String?, on id: Card.ID) async {
        guard let host else { return }
        let task: LanguageModelTask = selection == nil ? .libraryQuestions : .dictationCleanup
        guard host.isAIAvailable(for: task) else {
            return land(.failed(host.aiUnavailableReason ?? "", canTryAgain: true), on: id)
        }
        let request = selection.map { SelectionQuestion(question: question, selection: $0) }
        if let request, !request.fits(host.tokenBudget(for: task)) {
            return land(.failed(String(localized: "The selected text is too long to ask about."), canTryAgain: false), on: id)
        }
        let ask = host.askLibrary
        await ask.settled()
        guard !Task.isCancelled else { return }
        let begun: AskLibraryModel.Begun?
        if let request {
            let makeModel: @Sendable (String) async throws -> any LanguageModel = { [weak self] instructions in
                guard let self else { throw CancellationError() }
                return try await self.makeSelectionModel(instructions)
            }
            begun = ask.askAboutSelection(question, under: { self.selectionKey() }) { request.answer(from: makeModel) }
        } else {
            begun = ask.askAloud(question)
        }
        guard let begun else { return land(nil, on: id) }
        writing = begun.turn
        change(id) { $0.turnID = begun.turn }
        await begun.work.value
        guard !Task.isCancelled else { return }
        writing = nil
        land(ending(of: begun.turn, in: ask), on: id)
    }

    private func makeSelectionModel(_ instructions: String) async throws -> any LanguageModel {
        guard let host else { throw CancellationError() }
        return try await host.makeLanguageModel(for: .dictationCleanup, instructions: instructions)
    }

    /// What an answer about selected text runs on, so switching that service off ends it.
    private func selectionKey() -> ChatSessionKey {
        ChatSessionKey(
            entryID: nil, hasTranscript: false,
            model: host?.resolvedLanguageModelChoice(for: .dictationCleanup) ?? .onDevice,
            remoteAllowed: host?.allowsRemoteAIServices ?? false,
            servicesRevision: host?.aiServicesRevision ?? 0
        )
    }

    /// Nil once the turn is gone: cleared, stopped before its first word, or ended with its service.
    private func ending(of turnID: AskLibraryModel.Turn.ID, in ask: AskLibraryModel) -> Card.Ending? {
        guard let turn = ask.turns.first(where: { $0.id == turnID }) else { return nil }
        if let failure = turn.failure { return .failed(failure.message, canTryAgain: true) }
        guard let answer = turn.answer else { return nil }
        if answer.foundNothing, !turn.isAboutSelection {
            return .nothing(String(localized: "No recording holds the words of your question. Try other words."))
        }
        guard !answer.text.isEmpty else { return .failed(String(localized: "No response"), canTryAgain: true) }
        return .answered(turn.isAboutSelection ? answer.text : LibraryAnswer.withoutCitations(answer.text))
    }

    private func change(_ id: Card.ID, _ edit: (inout Card) -> Void) {
        guard var changed = card, changed.id == id else { return }
        edit(&changed)
        card = changed
    }

    private func land(_ ending: Card.Ending?, on id: Card.ID) {
        guard isUp, card?.id == id else { return }
        guard let ending else { return close() }
        change(id) { $0.ending = ending }
        host?.dictationController.speak(ending.words, .medium)
        leaveInTime()
    }

    /// Ends the question being answered; the words it has said stay in Ask Library.
    private func stopWriting() {
        run?.cancel()
        run = nil
        if let writing, let ask = host?.askLibrary, ask.arriving?.turnID == writing { ask.stop() }
        writing = nil
    }

    // MARK: - On the pill

    /// The answer as far as it is written, enough of it to fill the pill, without the [n] a pill can't open.
    var words: String {
        guard let card else { return "" }
        if let ending = card.ending { return ending.words }
        guard let turnID = card.turnID, let arriving = host?.askLibrary.arriving, arriving.turnID == turnID else { return "" }
        let said = String(arriving.live.shown.prefix(1_200))
        guard card.selection == nil else { return said }
        return LibraryAnswer.withoutCitations(said).replacing(/\s*\[[\d,;\s]*$/, with: "")
    }

    nonisolated static func readingTime(for words: String) -> Duration {
        .seconds(min(30, 6 + Double(words.count) / 15))
    }

    /// An answer goes by itself once it has been up long enough to read; a failure waits, as a dictation's does.
    private func leaveInTime() {
        leaving?.cancel()
        guard isUp, !pointerIsOver, let ending = card?.ending else { return }
        if case .failed = ending { return }
        let time = Self.readingTime(for: SpokenAnswerExcerpt(ending.words).text)
        leaving = Task { [weak self] in
            try? await Task.sleep(for: time)
            if !Task.isCancelled { self?.close() }
        }
    }

    func pointer(isOver: Bool) {
        pointerIsOver = isOver
        leaveInTime()
    }

    /// Escape and ×: nothing more is written.
    func end() {
        guard isUp, let card else { return }
        let said = words
        stopWriting()
        // What was said stays on the pill while it fades.
        if card.ending == nil, !said.isEmpty { change(card.id) { $0.ending = .answered(said) } }
        close()
    }

    private func close() {
        leaving?.cancel()
        isUp = false
        host?.dictationController.answerEnded()
    }

    /// The pill goes to something else. The answer goes on in Ask Library.
    func putAway() {
        guard isUp || card != nil else { return }
        leaving?.cancel()
        isUp = false
        card = nil
    }

    func pillWentDown() {
        leaving?.cancel()
        pointerIsOver = false
        if isUp { isUp = false }
    }

    // MARK: - Its buttons

    func insert() {
        guard isUp, case .answered(let words)? = card?.ending else { return }
        host?.dictationController.insertAnswer(words)
    }

    func copy() {
        guard case .answered(let words)? = card?.ending else { return }
        host?.copyDictationText(words)
    }

    func tryAgain() {
        guard isUp, let card, case .failed(_, canTryAgain: true)? = card.ending else { return }
        host?.refreshAIAvailability()
        change(card.id) {
            $0.ending = nil
            $0.turnID = nil
        }
        run = Task { await answer(card.question, about: card.selection, on: card.id) }
    }

    /// Ask Library with the question and its answer in it, or with the question in its field when it couldn't be asked.
    func askMore() {
        guard isUp, let card, let host else { return }
        let ask = host.askLibrary
        if card.turnID == nil, card.selection == nil, !ask.draftIsTyped { ask.draft = card.question }
        close()
        activate()
        let scope: AskLibraryModel.ScopeChoice? = card.selection == nil ? .all : nil
        guard host.openSceneWindowAction == nil else { return host.openAskLibrary(scope) }
        // A launch into the menu bar has no window yet to hand over the opener.
        host.bringMainWindowForward(activate: {})
        Task {
            for _ in 0..<40 where host.openSceneWindowAction == nil { try? await Task.sleep(for: .milliseconds(50)) }
            host.openAskLibrary(scope)
        }
    }
}
