import AppKit
import Foundation
import ParolaCore

/// The Ask Library window's conversation, one question at a time. Each question has its own scope, and the ones after it follow on.
@MainActor
@Observable
final class AskLibraryModel {
    struct Turn: Identifiable, Equatable {
        let id = UUID()
        let question: String
        var scope = ScopeChoice.all
        /// What the scope was called when the question was asked.
        var scopeName: String?
        /// Asked by voice about text selected in another app: no recording was read.
        var isAboutSelection = false
        /// It asked nothing, so no recording was read and no model ran.
        var smallTalk: SmallTalk?
        var answer: LibraryAnswer?
        var failure: AIFailure?
    }

    enum ScopeChoice: Hashable {
        case all
        case folder(UUID)
        case person(UUID)
        case lastDays(Int)
        case entries([LibraryEntry.ID])
    }

    /// What goes to the model for a turn; `shown` is what the page calls it.
    struct Question {
        let shown: String
        let text: String
        var reading = LibraryQuestionReading.matches
        /// It goes back in the field when it gets no answer.
        var isTyped = true
    }

    /// The answer being written, under the turn it belongs to.
    @MainActor
    @Observable
    final class Arriving {
        let turnID: Turn.ID
        let live = LiveReply()
        fileprivate(set) var passages: [LibraryPassage] = []
        @ObservationIgnored fileprivate var readPartsOf: Int?
        @ObservationIgnored fileprivate let question: Question
        /// The conversation the answer is remembered in; nil keeps it out of the questions after it.
        @ObservationIgnored fileprivate let session: LibraryQuestionSession?
        @ObservationIgnored fileprivate let key: ChatSessionKey?
        /// The key as it would be now, when the answer doesn't run on the model of library questions.
        @ObservationIgnored fileprivate let keyNow: (@MainActor () -> ChatSessionKey)?
        @ObservationIgnored fileprivate var work: Task<Void, Never>?

        fileprivate init(
            turnID: Turn.ID, question: Question, session: LibraryQuestionSession?, key: ChatSessionKey?,
            keyNow: (@MainActor () -> ChatSessionKey)?
        ) {
            self.turnID = turnID
            self.question = question
            self.session = session
            self.key = key
            self.keyNow = keyNow
        }

        fileprivate func end() {
            work?.cancel()
            live.end()
        }
    }

    static let dayRanges = [7, 30, 90]

    private(set) var scope: ScopeChoice = .all
    private(set) var turns: [Turn] = []
    private(set) var arriving: Arriving?
    private(set) var suggestions: [AskSuggestion] = []
    private var picked: AskSuggestion?
    var draft = ""
    /// The keyboard is in this window's field, so ⌘⏎ sends instead of ending a take.
    var composerHasKeyboard = false
    var isRunning: Bool { arriving != nil }
    @ObservationIgnored weak var app: AppModel?
    @ObservationIgnored private var session: LibraryQuestionSession?
    @ObservationIgnored private var sessionChoice: LanguageModelProviderChoice?
    /// The scope the suggestions were made for; picking one moves `scope` and leaves the list as it is.
    @ObservationIgnored private var offeredScope: ScopeChoice = .all
    @ObservationIgnored private var keepingStopped: Task<Void, Never>?

    init(app: AppModel? = nil) {
        self.app = app
    }

    /// The next question's scope; the answers so far stay.
    func setScope(_ choice: ScopeChoice) {
        guard choice != scope else { return }
        scope = choice
        offeredScope = choice
        refreshSuggestions()
    }

    func clear() {
        arriving?.end()
        arriving = nil
        turns = []
        session = nil
        offeredScope = scope
        refreshSuggestions()
    }

    /// Ends the answer at the words it has said; one stopped before its first word hands the question back.
    func stop() {
        endAnswer(because: nil)
    }

    /// Ends the answer for a reason other than the user's stop: one without a word yet keeps its question, with the reason.
    func giveUp(because reason: String) {
        endAnswer(because: reason)
    }

    private func endAnswer(because reason: String?) {
        guard let arriving else { return }
        let said = arriving.live.said.trimmingCharacters(in: .whitespacesAndNewlines)
        self.arriving = nil
        arriving.end()
        guard !said.isEmpty else {
            if let reason {
                update(arriving.turnID) { $0.failure = AIFailure(message: reason) }
            } else {
                turns.removeAll { $0.id == arriving.turnID }
                giveBack(arriving.question)
            }
            return
        }
        let answer = LibraryAnswer(
            question: arriving.question.text, text: said, passages: arriving.passages, readPartsOf: arriving.readPartsOf
        )
        update(arriving.turnID) { $0.answer = answer }
        guard let session = arriving.session else { return }
        let isAboutSelection = turns.first { $0.id == arriving.turnID }?.isAboutSelection == true
        keepingStopped = Task { await isAboutSelection ? session.keep(answer) : session.keepStopped(answer) }
    }

    /// Ends an answer that would go on with a service or key the user has since replaced or switched off, by the rule for a chat reply.
    func endOutdated(by key: @autoclosure () -> ChatSessionKey) {
        guard let arriving, let asked = arriving.key,
              !asked.mayGoOn(under: arriving.keyNow?() ?? key(), sameEntry: true) else { return }
        arriving.end()
        land(arriving, .failure(CancellationError()))
    }

    func ask() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !isRunning else { return }
        draft = ""
        if let smallTalk = SmallTalk(text) {
            reply(to: smallTalk, text)
            return
        }
        let isSuggested = picked?.question == text && picked?.scope == scope
        send(Question(shown: text, text: text, reading: isSuggested ? .everyRecording : .matches))
    }

    @discardableResult
    private func reply(to smallTalk: SmallTalk, _ text: String) -> Turn.ID {
        refreshSuggestions()
        let turn = Turn(question: text, scope: scope, scopeName: app?.askScopeName(scope), smallTalk: smallTalk)
        turns.append(turn)
        return turn.id
    }

    /// What Parola says when nothing was asked.
    static func words(for smallTalk: SmallTalk, bundle: Bundle = .main) -> String {
        switch smallTalk {
        case .greeting: String(localized: "Hello! What would you like to know from your recordings?", bundle: bundle)
        case .thanks: String(localized: "You're welcome!", bundle: bundle)
        case .help: String(localized: "Ask anything about your recordings. The answer comes from what was said in them, with a link to each line.", bundle: bundle)
        }
    }

    /// The prompt's answer, after ending one still on its way.
    func run(_ prompt: Prompt) {
        stop()
        send(Question(shown: prompt.displayName(), text: prompt.instructions, reading: .everyRecording, isTyped: false))
    }

    /// A question on its way: its turn, and the work that ends once its answer has landed.
    typealias Begun = (turn: Turn.ID, work: Task<Void, Never>)

    /// A question asked by voice, over the whole library. The window's scope and field stay as they are.
    func askAloud(_ text: String) -> Begun? {
        guard let app else { return nil }
        if let smallTalk = SmallTalk(text) { return (reply(to: smallTalk, text), Task {}) }
        let turn = Turn(question: text, scopeName: app.askScopeName(.all))
        let question = Question(shown: text, text: text, isTyped: false)
        return start(question, as: turn, in: currentSession(app), scope: .all, under: app.askLibrarySessionKey).map { (turn.id, $0) }
    }

    /// A question asked by voice about text selected in another app, answered by `events` on the model `key` names.
    func askAboutSelection(
        _ text: String, under key: @escaping @MainActor () -> ChatSessionKey,
        events: @escaping @MainActor () -> AsyncThrowingStream<LibraryAnswerEvent, any Error>
    ) -> Begun? {
        let turn = selectionTurn(text)
        let asked = key()
        var session: LibraryQuestionSession?
        if let app, Self.remembers(answerOf: asked.model, askedNext: app.resolvedLanguageModelChoice(for: .libraryQuestions)) {
            session = currentSession(app)
        }
        let question = Question(shown: text, text: text, isTyped: false)
        return begin(question, as: turn, keptIn: session, under: asked, keyNow: key, events: events).map { (turn.id, $0) }
    }

    /// A question asked by voice that no model was asked stays in the conversation, with why.
    func addUnanswered(_ text: String, aboutSelection: Bool, because reason: String) {
        if let last = turns.last, last.failure != nil, last.question == text { turns.removeLast() }
        var turn = aboutSelection ? selectionTurn(text) : Turn(question: text, scopeName: app?.askScopeName(.all))
        turn.failure = AIFailure(message: reason)
        turns.append(turn)
    }

    private func selectionTurn(_ question: String) -> Turn {
        Turn(question: question, scopeName: String(localized: "Selected Text"), isAboutSelection: true)
    }

    /// The next question sends the answers before it along, so one about selected text stays out unless the model asked next is on this Mac or wrote it.
    static func remembers(answerOf model: LanguageModelProviderChoice, askedNext next: LanguageModelProviderChoice) -> Bool {
        !next.isRemote || next == model
    }

    /// Returns once no answer is on its way, so a question asked by voice cuts none off.
    func settled() async {
        while let arriving {
            await arriving.work?.value
            if self.arriving === arriving { return }
        }
    }

    private func send(_ question: Question) {
        guard let app else { return }
        let turn = Turn(question: question.shown, scope: scope, scopeName: app.askScopeName(scope))
        start(question, as: turn, in: currentSession(app), scope: app.libraryQuestionScope(for: scope), under: app.askLibrarySessionKey)
    }

    /// Only the answer still in `arriving` lands: one that was stopped or cleared writes nothing more.
    @discardableResult
    func start(
        _ question: Question, as turn: Turn? = nil, in session: LibraryQuestionSession, scope: LibraryQuestionScope,
        under key: ChatSessionKey? = nil
    ) -> Task<Void, Never>? {
        begin(question, as: turn ?? Turn(question: question.shown), keptIn: session, under: key) {
            session.stream(question.text, reading: question.reading, in: scope)
        }
    }

    private func begin(
        _ question: Question, as turn: Turn, keptIn session: LibraryQuestionSession?, under key: ChatSessionKey?,
        keyNow: (@MainActor () -> ChatSessionKey)? = nil,
        events: @escaping @MainActor () -> AsyncThrowingStream<LibraryAnswerEvent, any Error>
    ) -> Task<Void, Never>? {
        guard arriving == nil else { return nil }
        if let last = turns.last, last.failure != nil, last.question == turn.question { turns.removeLast() }
        turns.append(turn)
        let arriving = Arriving(turnID: turn.id, question: question, session: session, key: key, keyNow: keyNow)
        self.arriving = arriving
        let work = Task { [weak self, keepingStopped] in
            await keepingStopped?.value
            do {
                for try await event in events() {
                    guard !Task.isCancelled else { return }
                    switch event {
                    case .began(let passages, let readPartsOf):
                        arriving.live.end()
                        arriving.passages = passages
                        arriving.readPartsOf = readPartsOf
                    case .delta(let delta):
                        arriving.live.append(delta, replyID: turn.id)
                    case .completed(let answer):
                        self?.land(arriving, .success(answer))
                        if turn.isAboutSelection, !answer.text.isEmpty { await session?.keep(answer) }
                    }
                }
            } catch {
                guard !Task.isCancelled else { return }
                self?.land(arriving, .failure(error))
            }
        }
        arriving.work = work
        return work
    }

    private func land(_ arriving: Arriving, _ outcome: Result<LibraryAnswer, any Error>) {
        guard self.arriving === arriving else { return }
        self.arriving = nil
        arriving.live.end()
        switch outcome {
        case .success(let answer):
            update(arriving.turnID) { $0.answer = answer }
        case .failure(is CancellationError):
            turns.removeAll { $0.id == arriving.turnID }
            giveBack(arriving.question)
        case .failure(let error):
            update(arriving.turnID) { $0.failure = AIFailure(FailureText.message(for: error), from: error) }
            giveBack(arriving.question)
        }
    }

    private func update(_ id: Turn.ID, _ change: (inout Turn) -> Void) {
        guard let index = turns.firstIndex(where: { $0.id == id }) else { return }
        change(&turns[index])
    }

    private func giveBack(_ question: Question) {
        guard question.isTyped, draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        draft = question.shown
    }

    // MARK: - Suggestions

    /// The field holds words of the user's own, which a suggestion must not replace.
    var draftIsTyped: Bool {
        !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && draft != picked?.question
    }

    /// Fills the field and picks the scope the question is about; sending is left to the user.
    func pick(_ suggestion: AskSuggestion) {
        guard !draftIsTyped else { return }
        picked = suggestion
        draft = suggestion.question
        scope = suggestion.scope
    }

    /// Reads the library again. A folder or person that is gone leaves the whole library.
    func refreshSuggestions() {
        guard let app else { return }
        if app.askScopeName(scope) == nil { scope = .all }
        if app.askScopeName(offeredScope) == nil { offeredScope = .all }
        let fresh = AskSuggestion.make(
            entries: app.libraryEntries, people: app.peopleController.people, folders: app.libraryFolders, scope: offeredScope,
            showsAITitle: app.settings.showAITitles
        )
        if fresh != suggestions { suggestions = fresh }
    }

    /// A new session whenever the model the questions run on has changed, so a switched-off service is never asked.
    private func currentSession(_ app: AppModel) -> LibraryQuestionSession {
        let choice = app.resolvedLanguageModelChoice(for: .libraryQuestions)
        if let session, sessionChoice == choice { return session }
        let made = app.makeLibraryQuestionSession(scope: app.libraryQuestionScope(for: scope))
        session = made
        sessionChoice = choice
        return made
    }

    static func copyText(_ answer: LibraryAnswer, bundle: Bundle = .main, title: (LibraryCitation) -> String) -> String {
        guard !answer.citations.isEmpty else { return answer.text }
        let sources = answer.citations.map { "[\($0.number)] \(title($0)), \(Timecode.format($0.start))" }
        return answer.text + "\n\n" + String(localized: "Sources:", bundle: bundle) + "\n" + sources.joined(separator: "\n")
    }
}

enum AskLibraryWindowScene {
    static let id = "ask-library"
}

extension AppModel {
    /// The scope the window's picker stands for, read against today for a range of days.
    func libraryQuestionScope(for choice: AskLibraryModel.ScopeChoice, now: Date = Date()) -> LibraryQuestionScope {
        switch choice {
        case .all: return .all
        case .folder(let id): return .folder(id)
        case .person(let id): return .person(id)
        case .entries(let ids): return .entries(ids)
        case .lastDays(let days):
            let start = Calendar.current.date(byAdding: .day, value: -days, to: Calendar.current.startOfDay(for: now)) ?? now
            return .dates(DateInterval(start: start, end: now.addingTimeInterval(1)))
        }
    }

    /// What the scope is called on screen, or nil when its folder or person is gone.
    func askScopeName(_ choice: AskLibraryModel.ScopeChoice) -> String? {
        switch choice {
        case .all: return String(localized: "Whole Library")
        case .folder(let id): return libraryFolders.pathComponents(of: id)?.last
        case .person(let id): return peopleController.people.first { $0.id == id }?.name
        case .lastDays(let days): return String(localized: "Last \(days) Days")
        case .entries(let ids):
            if ids.count == 1, let entry = libraryEntry(id: ids[0]) {
                return LibraryEntryDisplay.listTitle(for: entry, showsAITitle: settings.showAITitles)
            }
            return String(localized: "Picked in the List (\(ids.count))")
        }
    }

    /// The cited recording as the Library lists it, or as the answer read it once it is gone.
    func citedTitle(_ citation: LibraryCitation) -> String {
        guard let entry = libraryEntry(id: citation.entryID) else { return citation.title }
        return LibraryEntryDisplay.listTitle(for: entry, showsAITitle: settings.showAITitles)
    }

    func makeLibraryQuestionSession(scope: LibraryQuestionScope) -> LibraryQuestionSession {
        LibraryQuestionSession(
            scope: scope,
            source: LibraryStoreQuestionSource(store: library) { [weak self] in await self?.libraryFolders ?? .empty },
            budget: tokenBudget(for: .libraryQuestions),
            makeModel: libraryQuestionModelMaker()
        )
    }

    /// Builds the model for each question: on device unless the user picked a service for Library Questions.
    func libraryQuestionModelMaker(about transcript: Transcript? = nil) -> @Sendable (String) async throws -> any LanguageModel {
        { [weak self] instructions in
            guard let self else { throw CancellationError() }
            try await MainActor.run { try self.features.require(.ai) }
            return try await self.makeLanguageModel(for: .libraryQuestions, instructions: instructions, about: transcript)
        }
    }

    /// Why a question can't be asked now, or nil when it can.
    var libraryQuestionsUnavailableReason: String? {
        isAIAvailable(for: .libraryQuestions) ? nil : aiUnavailableReason
    }

    /// The first service a question could run on instead of Apple Intelligence, while Library Questions stays on this Mac.
    var libraryQuestionsOfferedService: AIServiceConfig? {
        guard resolvedLanguageModelChoice(for: .libraryQuestions) == .onDevice else { return nil }
        return visibleAIServices.first { $0.choice != .onDevice && !aiServicePaused($0) }
    }

    func openAskLibrary(_ scope: AskLibraryModel.ScopeChoice? = nil) {
        guard features.isEnabled(.ai) else { return }
        if let scope { askLibrary.setScope(scope) }
        refreshAIAvailability()
        openSceneWindowAction?(AskLibraryWindowScene.id)
    }

    func askAboutEntries(_ ids: [LibraryEntry.ID]) {
        openAskLibrary(.entries(ids))
    }

    func runPrompt(_ prompt: Prompt, overEntries ids: [LibraryEntry.ID]) {
        openAskLibrary(.entries(ids))
        askLibrary.run(prompt)
    }

    /// A citation opens its recording in the main window at the line its passage starts on.
    func openCitation(_ citation: LibraryCitation) {
        bringMainWindowForward()
        Task { [weak self] in
            guard let self, (try? await self.openEntry(citation.entryID)) != nil else { return }
            if let line = citation.line(in: self.transcript?.segments ?? []) { self.seekToSegment(id: line.id) }
        }
    }

    /// The prompts a set of recordings can be run through: the built-ins that read a transcript but Follow-up email, which is about one meeting, then the user's own.
    var promptsOverEntries: [Prompt] {
        (AskAIItems.find + AskAIItems.reshape).map(\.prompt).filter { $0.id != Prompt.followUpEmailID } + cachedDictationUserPrompts
    }
}
