import Foundation
import Testing
@testable import ParolaCore
@testable import ParolaDictation

@Suite("Dictation clean-up report")
struct DictationCleanupReportTests {
    private struct Unexplained: Error {}

    private let style = Prompt(name: "Cleanup", instructions: "c")

    private func processor(
        prompt: Prompt? = nil,
        clock: any Clock<Duration> = ContinuousClock(),
        runner: @escaping @Sendable (Prompt, String) async throws -> String?
    ) -> PromptDictationProcessor {
        PromptDictationProcessor(
            defaultPrompt: prompt ?? style, language: "en", cleanupClock: clock, cleanupRunner: runner
        )
    }

    @Test("a clean-up past its deadline says it took too long and leaves the text as spoken", .timeLimit(.minutes(1)))
    func timedOut() async {
        let clock = TestClock()
        let proc = processor(clock: clock) { _, _ in
            try await Task.sleep(for: .seconds(3_600))
            return "LATE"
        }
        let running = Task { await proc.processReporting("hello there") }
        await clock.waitForSleeper()
        clock.advance(by: .seconds(20))
        let result = await running.value
        #expect(result == ProcessedText(text: "Hello there", cleanupFailure: .timedOut))
    }

    @Test("a runner that gives nothing back reports an empty reply")
    func nilReply() async {
        let result = await processor { _, _ in nil }.processReporting("hello there")
        #expect(result == ProcessedText(text: "Hello there", cleanupFailure: .emptyReply))
    }

    @Test("a reply of only whitespace reports an empty reply")
    func blankReply() async {
        let result = await processor { _, _ in "  \n " }.processReporting("hello there")
        #expect(result == ProcessedText(text: "Hello there", cleanupFailure: .emptyReply))
    }

    @Test("an on-device model that can't be built reports it unavailable")
    func modelUnavailable() async {
        let result = await processor { _, _ in
            throw LanguageModelFactory.Failure.notAvailable("Apple Intelligence is still downloading.")
        }.processReporting("hello there")
        #expect(result == ProcessedText(text: "Hello there", cleanupFailure: .modelUnavailable))
    }

    @Test("a reply cut at the length limit is dropped whole: the text stays as spoken")
    func cutReply() async {
        let result = await processor { _, _ in throw ReplyCutOff() }.processReporting("hello there")
        #expect(result == ProcessedText(text: "Hello there", cleanupFailure: .replyCutOff))
    }

    @Test("a service failure keeps the name the runner gives it, and an unexplained error names no service")
    func serviceFailures() async {
        let named = await processor { _, _ in
            throw DictationCleanupFailure.serviceFailed(service: "Groq")
        }.processReporting("hello there")
        #expect(named.cleanupFailure == .serviceFailed(service: "Groq"))
        let unnamed = await processor { _, _ in throw Unexplained() }.processReporting("hello there")
        #expect(unnamed == ProcessedText(text: "Hello there", cleanupFailure: .serviceFailed(service: nil)))
    }

    @Test("a clean-up that works, a style without one and a lone trigger word report nothing")
    func nothingToReport() async {
        let cleaned = await processor { _, _ in "Hello there." }.processReporting("hello there")
        #expect(cleaned == ProcessedText(text: "Hello there.", cleanedUp: true, cleanupFailure: nil, styleID: style.id.uuidString))

        let voice = await PromptDictationProcessor(defaultPrompt: nil, language: "en").processReporting("hello there")
        #expect(voice == ProcessedText(text: "hello there", cleanupFailure: nil))

        var assistant = Prompt(name: "Assistant", instructions: "a")
        assistant.triggerWords = ["hey parola"]
        let trigger = PromptDictationProcessor(
            defaultPrompt: nil, triggerPrompts: [assistant], language: "en", cleanupRunner: { _, _ in nil }
        )
        #expect(await trigger.processReporting("hey parola") == ProcessedText(text: "", cleanupFailure: nil))
    }

    @Test("a take cancelled mid clean-up reports nothing", .timeLimit(.minutes(1)))
    func cancelReportsNothing() async {
        let started = AsyncStream<Void>.makeStream()
        let proc = processor { _, _ in
            started.continuation.yield()
            try await Task.sleep(for: .seconds(3_600))
            return "LATE"
        }
        let running = Task { await proc.processReporting("hello there") }
        for await _ in started.stream { break }
        running.cancel()
        let result = await running.value
        #expect(result == ProcessedText(text: "Hello there", cleanupFailure: nil))
    }

    @Test("a reason this build doesn't know reads as unknown, and the record still loads")
    func unknownReasonStillLoads() throws {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        let later = """
        {"version":1,"id":"5F2D3C1A-6C1B-4A55-9F4B-1D7F1A0C9E21","date":1000,"duration":2,"audioFileName":"a.m4a",
         "rawText":"hello there","finalText":"Hello there","outcome":{"inserted":{}},"cleanupFailure":{"tooLong":{"limit":9}}}
        """
        let decoded = try decoder.decode(DictationRecord.self, from: Data(later.utf8))
        #expect(decoded.cleanupFailure == .unknown)
        #expect(decoded.audioFileName == "a.m4a")
        let odd = try decoder.decode(DictationCleanupFailure.self, from: Data(#""soon""#.utf8))
        #expect(odd == .unknown)
        let reasons: [DictationCleanupFailure] = [
            .timedOut, .modelUnavailable, .fallbackUnavailable, .modelStopped, .serviceFailed(service: "Groq"),
            .serviceFailed(service: nil), .emptyReply, .snippetNotKept, .factsNotKept, .replyCutOff, .unknown,
            .notTranslated(.languagesMissing(source: "it", target: "en")), .notTranslated(.serviceFailed(service: nil)), .notTranslated(.numbersNotKept),
        ]
        let again = try decoder.decode([DictationCleanupFailure].self, from: JSONEncoder().encode(reasons))
        #expect(again == reasons)
    }

    @Test("the plain text path still returns the text as spoken when clean-up fails")
    func plainPathUnchanged() async {
        let text = await processor { _, _ in nil }.process("hello there")
        #expect(text == "Hello there")
    }

    @Test("a chain carries the clean-up's reason past the steps before it")
    func chainCarriesReason() async {
        let chain = CompositePostProcessor([
            FindReplacePostProcessor(rules: [FindReplaceRule(find: "there", replace: "world")]),
            processor { _, _ in nil },
        ])
        #expect(await chain.processReporting("hello there") == ProcessedText(text: "Hello world", cleanupFailure: .emptyReply))
        #expect(await chain.process("hello there") == "Hello world")
    }

    @Test("a take report's reason reaches its record")
    func reportReachesRecord() throws {
        let report = DictationTakeReport(
            endedAt: Date(timeIntervalSince1970: 1_000), duration: 2, target: nil, rawText: "hello there",
            finalText: "Hello there", outcome: .inserted, details: DictationTakeDetails(), cleanupFailure: .timedOut
        )
        let record = try #require(DictationHistoryPolicy.record(for: report))
        #expect(record.cleanupFailure == .timedOut)
    }

    @Test("a record written without a clean-up note still loads, and one with a note round-trips")
    func recordDecoding() throws {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        let older = """
        {"version":1,"id":"5F2D3C1A-6C1B-4A55-9F4B-1D7F1A0C9E21","date":1000,"duration":2,
         "rawText":"hello there","finalText":"Hello there","outcome":{"inserted":{}}}
        """
        let decoded = try decoder.decode(DictationRecord.self, from: Data(older.utf8))
        #expect(decoded.cleanupFailure == nil)
        #expect(decoded.finalText == "Hello there")

        var record = decoded
        record.cleanupFailure = .serviceFailed(service: "OpenAI")
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        let again = try decoder.decode(DictationRecord.self, from: encoder.encode(record))
        #expect(again == record)
    }
}
