import Foundation
import Observation
import ParolaCore

/// The questions on their way to an answer, one per entry. They live with the app's other AI runs, so leaving the Chat page
/// or opening another entry ends none of them, and how each one ended waits here until the page of its entry takes it in.
@MainActor
@Observable
final class ChatReplies {
    enum Ending: Equatable {
        case answered(ChatMessage)
        /// With no failure when the reply was ended from outside: its transcript was replaced, or its service switched off.
        case unanswered(AIFailure?)
    }

    enum Stopped: Equatable {
        case keep(ChatMessage)
        case unanswered
    }

    @MainActor
    @Observable
    final class Turn {
        let question: ChatMessage
        let live = LiveReply()
        /// Nil for a transcript that isn't saved yet.
        fileprivate(set) var entryID: LibraryEntry.ID?
        fileprivate(set) var ending: Ending?
        /// No word of the reply has come yet.
        fileprivate(set) var isWaiting = true
        var isReplying: Bool { ending == nil }
        @ObservationIgnored fileprivate let key: ChatSessionKey
        @ObservationIgnored fileprivate let session: TranscriptChatSession
        @ObservationIgnored fileprivate let keep: Keep
        @ObservationIgnored fileprivate var work: Task<Void, Never>?

        fileprivate init(question: ChatMessage, key: ChatSessionKey, session: TranscriptChatSession, keep: @escaping Keep) {
            self.question = question
            self.entryID = key.entryID
            self.key = key
            self.session = session
            self.keep = keep
        }

        fileprivate func end(_ ending: Ending) {
            work?.cancel()
            guard self.ending == nil else { return }
            self.ending = ending
        }
    }

    /// Writes a question and its reply into the entry they belong to.
    typealias Keep = @MainActor (_ turn: [ChatMessage], _ entryID: LibraryEntry.ID?) -> Void

    private var turns: [Turn] = []
    @ObservationIgnored private weak var jobs: AIJobRegistry?

    init(jobs: AIJobRegistry? = nil) {
        self.jobs = jobs
    }

    func turn(for entryID: LibraryEntry.ID?) -> Turn? {
        turns.first { $0.entryID == entryID }
    }

    /// Asks once `earlier` is done, so a reply stopped just before is in the history this question is asked after.
    @discardableResult
    func ask(
        _ question: ChatMessage,
        for key: ChatSessionKey,
        in session: TranscriptChatSession,
        after earlier: Task<Void, Never>? = nil,
        keep: @escaping Keep
    ) -> Task<Void, Never>? {
        guard turn(for: key.entryID)?.isReplying != true else { return nil }
        turns.removeAll { $0.entryID == key.entryID }
        let turn = Turn(question: question, key: key, session: session, keep: keep)
        turns.append(turn)
        let replyID = UUID()
        let work = Task { [jobs] in
            await earlier?.value
            jobs?.begin()
            defer { jobs?.end() }
            do {
                for try await event in session.stream(question.text, id: question.id) {
                    guard !Task.isCancelled else { return }
                    switch event {
                    case .delta(let delta):
                        turn.isWaiting = false
                        turn.live.append(delta, replyID: replyID)
                    case .completed(let reply):
                        turn.ending = .answered(reply)
                        turn.keep([question, reply], turn.entryID)
                    }
                }
            } catch {
                guard !Task.isCancelled else { return }
                turn.end(.unanswered(error is CancellationError ? nil : AIFailure(FailureText.cardMessage(for: error), from: error)))
            }
        }
        turn.work = work
        return work
    }

    /// Ends the reply at the words it has said, and keeps them in its entry.
    func stop(_ turn: Turn) -> (outcome: Stopped, saved: Task<Void, Never>?) {
        let outcome = Self.stopped(at: turn.live.said, replyID: turn.live.replyID)
        forget(turn)
        guard case .keep(let reply) = outcome else { return (outcome, nil) }
        return (outcome, Task {
            let history = await turn.session.keepStopped(question: turn.question, reply: reply)
            guard let asked = history.firstIndex(where: { $0.id == turn.question.id }), asked + 1 < history.count else { return }
            turn.keep([history[asked], history[asked + 1]], turn.entryID)
        })
    }

    /// The page has taken in how the turn ended, or the conversation was cleared.
    func forget(_ turn: Turn) {
        turn.work?.cancel()
        turn.live.end()
        turns.removeAll { $0 === turn }
    }

    /// A reply never goes on with a model, key or remote service the user has since replaced or switched off, or about content since trimmed.
    func endOutdated(by key: ChatSessionKey) {
        guard let turn = turn(for: key.entryID), !turn.key.answersAlike(key) else { return }
        turn.end(.unanswered(nil))
    }

    // MARK: - From the registry

    func cancelAll(for entryID: LibraryEntry.ID) {
        turn(for: entryID)?.end(.unanswered(nil))
    }

    func adoptUnsaved(as entryID: LibraryEntry.ID) {
        turn(for: nil)?.entryID = entryID
    }

    func cancelUnsaved() {
        if let turn = turn(for: nil) { forget(turn) }
    }

    // MARK: - Questions without an answer

    /// A stopped reply stays with the words it had said; one stopped before its first word hands the question back.
    static func stopped(at raw: String, replyID: UUID?) -> Stopped {
        let said = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return said.isEmpty ? .unanswered : .keep(ChatMessage(id: replyID ?? UUID(), role: .assistant, text: said))
    }

    /// Back into an empty composer; over a draft it stays in the conversation instead.
    static func takingBack(_ question: ChatMessage, from history: [ChatMessage], draft: String) -> (history: [ChatMessage], draft: String) {
        let others = history.filter { $0.id != question.id }
        let blank = draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return blank ? (others, question.text) : (others + [question], draft)
    }
}

private extension ChatSessionKey {
    /// The same but for the entry: a transcript saved while the reply comes is still the one that was asked about.
    func answersAlike(_ other: ChatSessionKey) -> Bool {
        var moved = self
        moved.entryID = other.entryID
        moved.hasTranscript = other.hasTranscript
        return moved == other
    }
}
