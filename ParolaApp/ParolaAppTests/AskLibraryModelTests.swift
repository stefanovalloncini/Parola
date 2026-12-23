import Foundation
import ParolaCore
import Testing
@testable import Parola

@MainActor
@Suite("Ask Library answers on their way")
struct AskLibraryModelTests {
    /// Streams what the test feeds it, one feed per question.
    private actor FedModel: LanguageModel {
        private var feeds: [AsyncThrowingStream<String, Error>]
        init(_ feeds: [AsyncThrowingStream<String, Error>]) { self.feeds = feeds }
        func respond(history: [ChatTurn]) async throws -> String { "" }
        private func next() -> AsyncThrowingStream<String, Error> { feeds.removeFirst() }
        nonisolated func stream(history: [ChatTurn]) -> AsyncThrowingStream<String, Error> {
            AsyncThrowingStream { continuation in
                Task {
                    do {
                        for try await piece in await self.next() { continuation.yield(piece) }
                        continuation.finish()
                    } catch {
                        continuation.finish(throwing: error)
                    }
                }
            }
        }
    }

    private struct TwoRecordings: LibraryQuestionSource {
        func entryIDs(in scope: LibraryQuestionScope) async -> [String]? { ["a", "b"] }
        func search(_ query: String, among allowed: Set<String>?) async -> [String] { ["a", "b"] }
        func document(_ id: String) async -> LibraryQuestionDocument? {
            LibraryQuestionDocument(
                id: id, title: "Planning", createdAt: Date(timeIntervalSince1970: 0),
                segments: [TranscriptSegment(id: 0, start: 0, end: 5, text: "the budget of \(id)")]
            )
        }
    }

    private typealias Feed = AsyncThrowingStream<String, Error>

    private func session(_ feeds: [Feed]) -> LibraryQuestionSession {
        let model = FedModel(feeds)
        return LibraryQuestionSession(scope: .all, source: TwoRecordings(), budget: .onDevice, makeModel: { _ in model })
    }

    private func question(_ text: String) -> AskLibraryModel.Question {
        AskLibraryModel.Question(shown: text, text: text)
    }

    @Test("an answer still coming after Clear, or after another question, lands nowhere", arguments: [true, false])
    func lateAnswerLandsNowhere(clears: Bool) async throws {
        let (first, firstFeed) = Feed.makeStream()
        let (second, secondFeed) = Feed.makeStream()
        let ask = AskLibraryModel()
        let session = session([first, second])

        let late = try #require(ask.start(question("What is the budget?"), in: session, scope: .all))
        firstFeed.yield("Ten [1]")
        await waitUntil { ask.arriving?.live.said == "Ten [1]" }
        if clears { ask.clear() } else { ask.stop() }
        let next = try #require(ask.start(question("And the budget after that?"), in: session, scope: .all))
        firstFeed.yield(" thousand")
        firstFeed.finish()
        await late.value
        #expect(ask.isRunning)
        secondFeed.yield("Twenty [2]")
        secondFeed.finish()
        await next.value

        let shown = ask.turns.map { $0.answer?.text }
        let remembered = await session.answers.map(\.text)
        #expect(shown == (clears ? ["Twenty [2]"] : ["Ten [1]", "Twenty [2]"]))
        #expect(remembered == (clears ? ["Twenty [2]"] : ["Ten [1]", "Twenty [2]"]))
        #expect(!ask.isRunning)
    }

    @Test("a greeting is answered without reading a recording or asking a model, and the question after it goes on as ever")
    func greetingAsksNoModel() async throws {
        let ask = AskLibraryModel()
        ask.draft = "Hello"
        ask.ask()
        #expect(ask.turns.map(\.smallTalk) == [.greeting])
        #expect(!ask.isRunning)
        #expect(ask.draft.isEmpty)

        let (feed, words) = Feed.makeStream()
        let work = try #require(ask.start(question("What is the budget?"), in: session([feed]), scope: .all))
        words.yield("Ten [1]")
        words.finish()
        await work.value
        #expect(ask.turns.last?.answer?.text == "Ten [1]")
        #expect(ask.turns.count == 2)
    }

    @Test("an answer refused partway leaves no words, and its question goes back unless something else was typed")
    func refusedAnswerHandsTheQuestionBack() async throws {
        for typed in ["", "Something else"] {
            let (feed, words) = Feed.makeStream()
            let ask = AskLibraryModel()
            let work = try #require(ask.start(question("What is the budget?"), in: session([feed]), scope: .all))
            ask.draft = typed
            words.yield("Half of")
            words.finish(throwing: CloudLLMError.declined(provider: .openAI))
            await work.value

            #expect(ask.turns.count == 1)
            #expect(ask.turns.first?.answer == nil)
            #expect(ask.turns.first?.failure != nil)
            #expect(ask.arriving == nil)
            #expect(ask.draft == (typed.isEmpty ? "What is the budget?" : typed))
        }
    }

    @Test("each [n] opens the recording its passage came from, and a number without one is no link")
    func citationsOpenTheirRecording() async throws {
        let (feed, words) = Feed.makeStream()
        let ask = AskLibraryModel()
        let work = try #require(ask.start(question("What is the budget?"), in: session([feed]), scope: .all))
        words.yield("Twenty [2], or ten and twenty [1, 2], or [7].")
        words.finish()
        await work.value

        let answer = try #require(ask.turns.first?.answer)
        let linked = AskCitationLinks.linking(answer.passages, in: AttributedString(answer.text))
        var opened: [String] = []
        for run in linked.runs {
            guard let url = run.link else { continue }
            opened.append(try #require(AskCitationLinks.citation(for: url, in: answer.passages)).entryID)
        }
        #expect(opened == ["b", "a", "b"])
        #expect(AskSource.all(in: answer).map(\.id) == ["a", "b"])
    }
}
