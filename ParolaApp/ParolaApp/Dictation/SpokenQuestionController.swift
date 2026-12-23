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
    // MARK: - Personal data
    var hiddenOnline: PersonalDataRules? { get }
    func outgoingAnswer(_ answer: String) async -> String
    // MARK: - Windows
    var openSceneWindowAction: ((String) -> Void)? { get }
    func bringMainWindowForward(activate: () -> Void)
    var quitPending: Bool { get }
    // MARK: - AI
    var aiUnavailableReason: String? { get }
    var allowsRemoteAIServices: Bool { get }
    var aiServicesRevision: Int { get }
    @discardableResult func refreshAIAvailability() -> Task<Void, Never>?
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
        /// Whether it is about text selected in another app, else about the library; nil until that is read.
        fileprivate(set) var isAboutSelection: Bool?
        /// The selected text it is about.
        fileprivate(set) var selection: String?
        /// Ask Library is still writing the answer to a question typed there.
        fileprivate(set) var isQueued = false
        /// Its turn in Ask Library, once it is asked.
        fileprivate(set) var turnID: AskLibraryModel.Turn.ID?
        fileprivate(set) var ending: Ending?
    }

    /// The question being answered, on the pill or not.
    private struct Asking {
        let id: Card.ID
        let question: String
        var isAboutSelection = false
        var turnID: AskLibraryModel.Turn.ID?
    }

    /// What the pill shows, kept while the pill fades out.
    private(set) var card: Card?
    private(set) var isUp = false
    /// Insert would take the place of text selected in the app in front.
    private(set) var replaces = false
    /// Answers `asking`. It ends after the answer's last change here.
    @ObservationIgnored private(set) var run: Task<Void, Never>?
    @ObservationIgnored private(set) var inserting: Task<Void, Never>?
    @ObservationIgnored private var asking: Asking?
    @ObservationIgnored private var looking: Task<Void, Never>?
    @ObservationIgnored private var leaving: Task<Void, Never>?
    @ObservationIgnored private var pointerIsOver = false
    @ObservationIgnored private weak var host: (any SpokenQuestionHost)?
    /// What the app with this process has selected.
    @ObservationIgnored var readSelection: @Sendable (Int32) async -> EditSelection = { await EditSelectionReader.forQuestion(in: $0).read() }
    /// What Accessibility says is selected in the app in front now.
    @ObservationIgnored var selectionNow: @Sendable () async -> AXSelection = { await MacContextSource().editSelection() }
    @ObservationIgnored var activate: @MainActor () -> Void = { NSApp.activate(ignoringOtherApps: true) }

    func connect(to host: any SpokenQuestionHost) {
        precondition(self.host == nil, "questions by voice connect to their host once")
        self.host = host
    }

    // MARK: - The take

    /// A press marked as a question: no audio kept, and what it heard comes here with the word list's spellings. Dictation has no way to type it.
    func takeConfiguration(_ configuration: DictationPipelineConfiguration, words rules: FindReplacePostProcessor) -> DictationPipelineConfiguration {
        host?.refreshAIAvailability()
        var configuration = configuration
        configuration.keepsAudio = false
        configuration.bind = nil
        configuration.handover = { [weak self] target in
            // Read as the key is let go: once the words are written, something else may be selected.
            let selected = Task { [weak self] in await self?.selection(in: target) }
            return DictationHandover(
                words: { [weak self] heard in await self?.receive(await rules.process(heard), about: selected) },
                missed: { [weak self] outcome, heard in await self?.missed(outcome, heard: heard) }
            )
        }
        return configuration
    }

    /// Runs in the take's own task, so a take dropped on the way here asks nothing; neither does one a quit left.
    private func receive(_ question: String, about selected: Task<String?, Never>) {
        guard !Task.isCancelled, host?.quitPending == false else { return }
        heard(question, about: selected)
    }

    private func missed(_ outcome: DictationOutcome, heard: String) {
        host?.dictationController.questionTakeEnded(outcome)
        guard !heard.isEmpty, let reason = outcome.reason else { return }
        host?.askLibrary.addUnanswered(heard, aboutSelection: false, because: FailureText.reason(reason))
    }

    /// Asks what a take heard, in place of a question still being answered. The pill shows it unless another take is listening by now.
    func heard(_ question: String, about selected: Task<String?, Never>) {
        guard let host else { return }
        stopAsking(because: String(localized: "You asked another question before this one was answered."))
        leaving?.cancel()
        let controller = host.dictationController
        controller.questionTakeEnded(nil)
        let shown = Card(question: question)
        asking = Asking(id: shown.id, question: question)
        replaces = false
        isUp = controller.state != .listening
        card = isUp ? shown : nil
        if isUp { controller.answerBegan() }
        run = Task {
            let selection = await selected.value
            guard !Task.isCancelled else { return }
            asking?.isAboutSelection = selection != nil
            change(shown.id) {
                $0.isAboutSelection = selection != nil
                $0.selection = selection
            }
            replaces = selection != nil
            await answer(question, about: selection, on: shown.id)
        }
    }

    // MARK: - The answer

    /// A password field, and an app that can't say what it has selected or is no longer in front, count as nothing selected.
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
        if ask.isRunning {
            change(id) { $0.isQueued = true }
            await ask.settled()
            change(id) { $0.isQueued = false }
        }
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
        asking?.turnID = begun.turn
        change(id) { $0.turnID = begun.turn }
        await begun.work.value
        guard !Task.isCancelled else { return }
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
            servicesRevision: host?.aiServicesRevision ?? 0,
            hidden: host?.hiddenOnline
        )
    }

    /// Nil once the turn is gone: cleared, stopped before its first word, or ended with its service.
    private func ending(of turnID: AskLibraryModel.Turn.ID, in ask: AskLibraryModel) -> Card.Ending? {
        guard let turn = ask.turns.first(where: { $0.id == turnID }) else { return nil }
        if let failure = turn.failure { return .failed(failure.message, canTryAgain: true) }
        if let smallTalk = turn.smallTalk { return .answered(AskLibraryModel.words(for: smallTalk)) }
        guard let answer = turn.answer else { return nil }
        if answer.foundNothing, !turn.isAboutSelection {
            return .nothing(answer.missedPeriod ? String(localized: "Nothing was recorded then.") : String(localized: "No recording holds the words of your question. Try other words."))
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
        let asked = asking
        asking = nil
        guard isUp, card?.id == id else {
            // The pill went to something else meanwhile, so Ask Library says why there is no answer.
            if let asked, asked.turnID == nil, case .failed(let reason, _)? = ending {
                host?.askLibrary.addUnanswered(asked.question, aboutSelection: asked.isAboutSelection, because: reason)
            }
            return
        }
        guard let ending else { return close() }
        change(id) { $0.ending = ending }
        host?.dictationController.speak(ending.words, .medium)
        if case .answered = ending { lookAtSelection() }
        leaveInTime()
    }

    /// Ends the question being answered. The words it has said stay in Ask Library, and so does a question without any when there is a `reason` to give; the person's own end leaves nothing.
    private func stopAsking(because reason: String? = nil) {
        run?.cancel()
        run = nil
        guard let asked = asking, let ask = host?.askLibrary else { return }
        asking = nil
        if let turnID = asked.turnID {
            guard ask.arriving?.turnID == turnID else { return }
            if let reason { ask.giveUp(because: reason) } else { ask.stop() }
        } else if let reason {
            ask.addUnanswered(asked.question, aboutSelection: asked.isAboutSelection, because: reason)
        }
    }

    // MARK: - On the pill

    /// The answer as far as it is written, enough of it to fill the pill, without the [n] a pill can't open.
    var words: String {
        guard let card else { return "" }
        if let ending = card.ending { return ending.words }
        guard let turnID = card.turnID, let ask = host?.askLibrary else { return "" }
        // An answer that has just landed is on its turn before its ending is on the card.
        let shown = if let arriving = ask.arriving, arriving.turnID == turnID {
            arriving.live.shown
        } else {
            ask.turns.first(where: { $0.id == turnID })?.answer?.text ?? ""
        }
        let said = String(shown.prefix(1_200))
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
        if isOver, isUp, case .answered? = card?.ending { lookAtSelection() }
    }

    /// Escape and ×: nothing more is written.
    func end() {
        guard isUp, let card else { return }
        let said = words
        stopAsking()
        // What was said stays on the pill while it fades.
        if card.ending == nil, !said.isEmpty { change(card.id) { $0.ending = .answered(said) } }
        close()
    }

    /// A quit leaves nobody to read an answer: nothing more is sent.
    func endForQuit() {
        stopAsking()
        if isUp { close() }
    }

    private func close() {
        leaving?.cancel()
        isUp = false
        host?.dictationController.answerEnded()
    }

    /// The pill goes to something else. The answer goes on in Ask Library, which also keeps a question that couldn't be asked.
    func putAway() {
        guard isUp || card != nil else { return }
        leaving?.cancel()
        if isUp { keepUnasked() }
        isUp = false
        card = nil
    }

    func pillWentDown() {
        leaving?.cancel()
        pointerIsOver = false
        if isUp { isUp = false }
    }

    // MARK: - Its buttons

    /// The answer goes in as the button says. Over a selection it didn't speak of, the first press only turns it into Replace.
    func insert() {
        guard isUp, inserting == nil, let card, case .answered(let words)? = card.ending else { return }
        inserting = Task {
            defer { inserting = nil }
            let found = await wouldReplace()
            guard isUp, self.card?.id == card.id else { return }
            let saidSo = replaces
            looking?.cancel()
            replaces = found
            guard saidSo || !found else { return }
            let outgoing = await self.outgoing(words, of: card)
            guard isUp, self.card?.id == card.id else { return }
            await host?.dictationController.insertAnswer(outgoing)?.value
        }
    }

    /// Looked at as an answer lands and as the pointer reaches the pill, so the button is right by the time it is pressed.
    private func lookAtSelection() {
        looking?.cancel()
        looking = Task {
            let found = await wouldReplace()
            if !Task.isCancelled { replaces = found }
        }
    }

    /// An app that can't say is taken to have the text the question was about selected still.
    private func wouldReplace() async -> Bool {
        switch await selectionNow() {
        case .text: true
        case .none, .secure: false
        case .unknown: card?.selection != nil
        }
    }

    func copy() {
        guard let card, case .answered(let words)? = card.ending else { return }
        Task { host?.copyDictationText(await outgoing(words, of: card)) }
    }

    /// What the library says leaves it with personal data hidden, when it is to be. An answer about the text another app has selected goes
    /// back to that app as it came.
    private func outgoing(_ words: String, of card: Card) async -> String {
        guard card.selection == nil, let host else { return words }
        return await host.outgoingAnswer(words)
    }

    func tryAgain() {
        guard isUp, let card, case .failed(_, canTryAgain: true)? = card.ending else { return }
        change(card.id) {
            $0.ending = nil
            $0.turnID = nil
        }
        asking = Asking(id: card.id, question: card.question, isAboutSelection: card.selection != nil)
        run = Task {
            await host?.refreshAIAvailability()?.value
            guard !Task.isCancelled else { return }
            await answer(card.question, about: card.selection, on: card.id)
        }
    }

    /// A question no model was asked is on no turn yet: Ask Library gets it, with why.
    private func keepUnasked() {
        guard let card, card.turnID == nil, case .failed(let reason, _)? = card.ending else { return }
        host?.askLibrary.addUnanswered(card.question, aboutSelection: card.selection != nil, because: reason)
    }

    /// Ask Library with the question and what came of it. One about the library that couldn't be asked is in its field too.
    func askMore() {
        guard isUp, let card, let host else { return }
        keepUnasked()
        if card.turnID == nil, card.selection == nil, !host.askLibrary.draftIsTyped { host.askLibrary.draft = card.question }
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
