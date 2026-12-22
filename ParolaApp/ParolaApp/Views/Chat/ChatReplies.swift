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
        /// Let go once the turn has ended: it holds the whole transcript.
        @ObservationIgnored fileprivate var session: TranscriptChatSession?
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
            guard self.ending == nil else { return }
            self.ending = ending
            session = nil
        }
    }

    /// Writes a question and its reply into the entry they belong to.
    typealias Keep = @MainActor (_ turn: [ChatMessage], _ entryID: LibraryEntry.ID?) -> Void

    private var turns: [Turn] = []
    /// What was typed and not sent yet, per entry.
    private var drafts: [LibraryEntry.ID?: String] = [:]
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
        if let entryID = key.entryID, jobs?.held.contains(entryID) == true {
            turn.end(.unanswered(AIFailure(message: AppModel.trimBusyNote())))
            return nil
        }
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
                        turn.end(.answered(reply))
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
        let session = turn.session
        forget(turn)
        guard case .keep(let reply) = outcome, let session else { return (outcome, nil) }
        return (outcome, Task {
            let history = await session.keepStopped(question: turn.question, reply: reply)
            guard let asked = history.firstIndex(where: { $0.id == turn.question.id }), asked + 1 < history.count else { return }
            turn.keep([history[asked], history[asked + 1]], turn.entryID)
        })
    }

    /// The page has taken in how the turn ended, or the conversation was cleared.
    func forget(_ turn: Turn) {
        turn.work?.cancel()
        turn.live.end()
        turn.session = nil
        turns.removeAll { $0 === turn }
    }

    /// Whichever entry it is for, a reply never goes on with a service or key the user has since replaced or switched off.
    /// `key` is the open entry's; that one's reply doesn't go on about content since trimmed either.
    func endOutdated(by key: @autoclosure () -> ChatSessionKey) {
        let running = turns.filter(\.isReplying)
        guard !running.isEmpty else { return }
        let now = key()
        for turn in running where !turn.key.mayGoOn(under: now, sameEntry: turn.entryID == now.entryID) { giveUp(turn) }
    }

    /// Ends a reply still on its way; its question waits for the page.
    private func giveUp(_ turn: Turn) {
        turn.work?.cancel()
        turn.end(.unanswered(nil))
    }

    // MARK: - Drafts

    func draft(for entryID: LibraryEntry.ID?) -> String {
        drafts[entryID] ?? ""
    }

    func setDraft(_ text: String, for entryID: LibraryEntry.ID?) {
        if text.isEmpty { drafts.removeValue(forKey: entryID) } else { drafts[entryID] = text }
    }

    // MARK: - From the registry

    /// The transcript was replaced, or with `isDeleted` its entry is gone. How an earlier question ended belongs to the old one.
    func cancelAll(for entryID: LibraryEntry.ID, isDeleted: Bool) {
        guard let turn = turn(for: entryID) else { return }
        if turn.isReplying, !isDeleted { giveUp(turn) } else { forget(turn) }
    }

    /// An answer that came before the save had no entry to be written into.
    func adoptUnsaved(as entryID: LibraryEntry.ID) {
        if let draft = drafts.removeValue(forKey: nil) { setDraft(draft, for: entryID) }
        guard let turn = turn(for: nil) else { return }
        turn.entryID = entryID
        if case .answered(let reply)? = turn.ending { turn.keep([turn.question, reply], entryID) }
    }

    func cancelUnsaved() {
        if let turn = turn(for: nil) { forget(turn) }
        drafts.removeValue(forKey: nil)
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
    /// Whether a reply asked with this key may go on now. One from a model on this Mac needs no service or key, so it always
    /// may; a transcript saved while the reply comes is still the one that was asked about.
    func mayGoOn(under now: ChatSessionKey, sameEntry: Bool) -> Bool {
        if sameEntry, contentID != now.contentID { return false }
        switch model {
        case .onDevice, .localModel:
            return true
        case .cloud, .ollama, .custom:
            return model == now.model && remoteAllowed == now.remoteAllowed && servicesRevision == now.servicesRevision
        }
    }
}
