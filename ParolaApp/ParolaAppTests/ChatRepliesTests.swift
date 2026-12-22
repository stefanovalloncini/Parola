import Foundation
import Testing
@testable import Parola
import ParolaCore

@MainActor
@Suite("Chat replies on their way")
struct ChatRepliesTests {
    /// Streams what the test feeds it.
    private struct FedModel: LanguageModel {
        let pieces: AsyncThrowingStream<String, Error>
        func respond(history: [ChatTurn]) async throws -> String { "" }
        func stream(history: [ChatTurn]) -> AsyncThrowingStream<String, Error> { pieces }
    }

    private struct ServerGone: LocalizedError {
        var errorDescription: String? { "The server isn't answering." }
    }

    @MainActor
    private final class Kept {
        var turns: [LibraryEntry.ID?: [String]] = [:]
    }

    private struct Asked {
        let feed: AsyncThrowingStream<String, Error>.Continuation
        let work: Task<Void, Never>
    }

    private let jobs = AIJobRegistry()
    private let kept = Kept()
    private var replies: ChatReplies { jobs.chatReplies }

    private func ask(_ text: String, of entryID: LibraryEntry.ID) throws -> Asked {
        let (pieces, feed) = AsyncThrowingStream<String, Error>.makeStream()
        let session = TranscriptChatSession(
            transcript: Transcript(segments: [TranscriptSegment(id: 0, start: 0, end: 1, text: entryID)], language: "en", modelName: "stub"),
            model: FedModel(pieces: pieces)
        )
        let question = ChatMessage(role: .user, text: text)
        let work = replies.ask(question, for: ChatSessionKey(entryID: entryID, hasTranscript: true), in: session) { [kept] turn, owner in
            kept.turns[owner] = turn.map(\.text)
        }
        return Asked(feed: feed, work: try #require(work))
    }

    @Test("a reply that lands after its page was left goes to its own entry, and a failure waits there for the page")
    func repliesLandInTheirOwnEntry() async throws {
        let first = try ask("When do we ship?", of: "a")
        let second = try ask("Who ships it?", of: "b")
        second.feed.finish(throwing: ServerGone())
        await second.work.value
        first.feed.yield("We ship ")
        first.feed.yield("on Friday")
        first.feed.finish()
        await first.work.value

        #expect(kept.turns == ["a": ["When do we ship?", "We ship on Friday"]])
        guard case .answered(let reply)? = replies.turn(for: "a")?.ending else {
            Issue.record("the reply isn't there for its page")
            return
        }
        #expect(reply.text == "We ship on Friday")
        #expect(replies.turn(for: "b")?.question.text == "Who ships it?")
        #expect(replies.turn(for: "b")?.ending == .unanswered(AIFailure(message: "The server isn't answering.")))
        #expect(jobs.isIdle)
    }

    @Test("deleting an entry ends its reply and no other")
    func deletingEndsOnlyItsReply() async throws {
        let deleted = try ask("When do we ship?", of: "a")
        let other = try ask("Who ships it?", of: "b")
        jobs.cancelAll(for: "a")
        for asked in [deleted, other] {
            asked.feed.yield("Sam does")
            asked.feed.finish()
            await asked.work.value
        }
        #expect(kept.turns == ["b": ["Who ships it?", "Sam does"]])
    }

    @Test("an answer the page hasn't taken in goes with the transcript it was about; a question still waiting comes back")
    func replacedTranscriptDropsItsAnswer() async throws {
        let answered = try ask("When do we ship?", of: "a")
        answered.feed.yield("On Friday")
        answered.feed.finish()
        await answered.work.value
        let waiting = try ask("Who ships it?", of: "b")

        jobs.cancelAll(for: "a")
        jobs.cancelAll(for: "b")
        await waiting.work.value

        #expect(kept.turns == ["a": ["When do we ship?", "On Friday"]])
        #expect(replies.turn(for: "a") == nil)
        #expect(replies.turn(for: "b")?.ending == .unanswered(nil))
    }

    @Test("a reply stopped part-way keeps the words it had said in its entry, and one stopped before a word gives its question back")
    func stoppedReplyKeepsItsWords() async throws {
        let asked = try ask("What was decided?", of: "a")
        let turn = try #require(replies.turn(for: "a"))
        asked.feed.yield("We ship on Fri ")
        await waitUntil { !turn.isWaiting }
        let stopped = replies.stop(turn)
        await stopped.saved?.value
        #expect(kept.turns == ["a": ["What was decided?", "We ship on Fri"]])
        #expect(replies.turn(for: "a") == nil)

        _ = try ask("And then?", of: "b")
        let silent = try #require(replies.turn(for: "b"))
        #expect(replies.stop(silent).outcome == .unanswered)
        #expect(kept.turns["b"] == nil)
    }

    @Test("a typed draft stays with its entry, and an unsaved transcript's goes with it")
    func draftsStayWithTheirEntry() {
        replies.setDraft("Who ships it?", for: "a")
        replies.setDraft("What was decided?", for: nil)
        jobs.adoptUnsaved(as: "b")
        #expect(replies.draft(for: "a") == "Who ships it?")
        #expect(replies.draft(for: "b") == "What was decided?")
        #expect(replies.draft(for: nil).isEmpty)

        replies.setDraft("And then?", for: nil)
        jobs.cancelUnsaved()
        #expect(replies.draft(for: nil).isEmpty)
        jobs.cancelAll(for: "a")
        #expect(replies.draft(for: "a") == "Who ships it?")
    }
}
