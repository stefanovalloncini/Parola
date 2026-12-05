import AppKit
import Foundation
import ParolaCore

/// The Ask Library window's conversation: one session per scope and model, asked one question at a time.
@MainActor
@Observable
final class AskLibraryModel {
    struct Turn: Identifiable, Equatable {
        let id = UUID()
        let question: String
        var answer: LibraryAnswer?
        var failure: String?
    }

    enum ScopeChoice: Hashable {
        case all
        case folder(UUID)
        case person(UUID)
        case lastDays(Int)
        case entries([LibraryEntry.ID])
    }

    static let dayRanges = [7, 30, 90]

    private(set) var scope: ScopeChoice = .all
    private(set) var turns: [Turn] = []
    var draft = ""
    private(set) var isRunning = false
    @ObservationIgnored weak var app: AppModel?
    @ObservationIgnored private var session: LibraryQuestionSession?
    @ObservationIgnored private var sessionChoice: LanguageModelProviderChoice?
    @ObservationIgnored private var running: Task<Void, Never>?

    init(app: AppModel? = nil) {
        self.app = app
    }

    func setScope(_ choice: ScopeChoice) {
        guard choice != scope else { return }
        scope = choice
        clear()
    }

    func clear() {
        running?.cancel()
        running = nil
        isRunning = false
        turns = []
        session = nil
    }

    func stop() {
        running?.cancel()
    }

    func ask() {
        let question = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty, !isRunning else { return }
        draft = ""
        start(question) { try await $0.ask(question) }
    }

    func run(_ prompt: Prompt) {
        guard !isRunning else { return }
        start(prompt.displayName()) { try await $0.run(prompt) }
    }

    private func start(_ question: String, _ work: @escaping @Sendable (LibraryQuestionSession) async throws -> LibraryAnswer) {
        guard let app else { return }
        let turn = Turn(question: question)
        turns.append(turn)
        isRunning = true
        let session = currentSession(app)
        running = Task { [weak self] in
            let outcome: Result<LibraryAnswer, any Error>
            do {
                outcome = .success(try await work(session))
            } catch {
                outcome = .failure(error)
            }
            self?.land(outcome, for: turn.id)
        }
    }

    private func land(_ outcome: Result<LibraryAnswer, any Error>, for id: Turn.ID) {
        isRunning = false
        running = nil
        guard let index = turns.firstIndex(where: { $0.id == id }) else { return }
        switch outcome {
        case .success(let answer):
            turns[index].answer = answer
        case .failure(is CancellationError):
            turns.remove(at: index)
        case .failure(let error):
            turns[index].failure = FailureText.message(for: error)
        }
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

    /// The conversation as plain text, each answer followed by its sources.
    var transcriptText: String {
        turns.compactMap { turn -> String? in
            guard let answer = turn.answer else { return nil }
            return "\(turn.question)\n\n" + AskLibraryModel.copyText(answer)
        }
        .joined(separator: "\n\n")
    }

    nonisolated static func copyText(_ answer: LibraryAnswer, bundle: Bundle = .main) -> String {
        guard !answer.citations.isEmpty else { return answer.text }
        let sources = answer.citations.map { "[\($0.number)] \($0.title), \(Timecode.format($0.start))" }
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

    func makeLibraryQuestionSession(scope: LibraryQuestionScope) -> LibraryQuestionSession {
        LibraryQuestionSession(
            scope: scope,
            source: LibraryStoreQuestionSource(store: library, folders: libraryFolders),
            budget: tokenBudget(for: .libraryQuestions),
            makeModel: libraryQuestionModelMaker()
        )
    }

    /// Builds the model for each question: on device unless the user picked a service for Library Questions.
    func libraryQuestionModelMaker() -> @Sendable (String) async throws -> any LanguageModel {
        { [weak self] instructions in
            guard let self else { throw CancellationError() }
            try await MainActor.run { try self.features.require(.ai) }
            return try await self.makeLanguageModel(for: .libraryQuestions, instructions: instructions)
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
            self.seekToSegment(id: citation.segmentID)
        }
    }

    /// The prompts a set of recordings can be run through: the built-ins that read a transcript, then the user's own.
    var promptsOverEntries: [Prompt] {
        (AskAIItems.find + AskAIItems.reshape).map(\.prompt) + cachedDictationUserPrompts
    }
}
