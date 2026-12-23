import Foundation
import Testing
@testable import Parola
import ParolaCore

@Suite("Writing summaries")
@MainActor
struct SummaryRunsTests {
    /// Answers with the first line it was given, once it may.
    private actor Writer {
        private(set) var asked: [Transcript] = []
        private var isHeld = true
        private let failure: (any Error)?

        init(failure: (any Error)? = nil) { self.failure = failure }

        func release() { isHeld = false }

        func write(_ transcript: Transcript) async throws -> Summary {
            asked.append(transcript)
            while isHeld { try await Task.sleep(for: .milliseconds(5)) }
            if let failure { throw failure }
            return Summary(
                text: "about \(transcript.segments[0].text)", chapters: [Chapter(title: "Start", start: 0)], actionItems: ["Anna: call the printer"]
            )
        }
    }

    private let library = LibraryStore(
        libraryURL: FileManager.default.temporaryDirectory.appending(path: "parola-summaries-\(UUID().uuidString)"), extraIndexer: nil
    )

    private func runs(_ writer: Writer) -> SummaryRuns {
        let runs = SummaryRuns(library: library)
        runs.write = { transcript, _ in try await writer.write(transcript) }
        return runs
    }

    private func add(_ text: String = "the budget", summary: Summary? = nil, chapters: [Chapter]? = nil) async throws -> LibraryEntry.ID {
        try await library.add(
            transcript: Transcript(
                segments: [TranscriptSegment(id: 0, start: 0, end: 1, text: text, speaker: "Anna")],
                language: "en", modelName: "openai_whisper-tiny", summary: summary, chapters: chapters
            ),
            audioSource: nil
        ).id
    }

    private func stored(_ id: LibraryEntry.ID) async throws -> Transcript { try await library.load(id).document.transcript }

    @Test("asked for twice it is written once, and lands with no page to wait for it, beside the chapters there were", .timeLimit(.minutes(1)))
    func landsOnce() async throws {
        let id = try await add(chapters: [Chapter(title: "Kept", start: 0)])
        let writer = Writer(), runs = runs(writer)

        runs.start(for: id)
        runs.start(for: id)
        await writer.release()
        try await pollUntil { !runs.isWriting(id) }

        #expect(await writer.asked.count == 1)
        #expect(try await stored(id).summary?.text == "about the budget")
        #expect(try await stored(id).chapters?.map(\.title) == ["Kept"])
        #expect(runs.failures[id] == nil)
    }

    @Test("a recording transcribed again meanwhile keeps its new words, and the summary is written from those", .timeLimit(.minutes(1)))
    func transcribedAgain() async throws {
        let id = try await add()
        let writer = Writer(), runs = runs(writer)
        let run = runs.start(for: id)
        while await writer.asked.isEmpty { await Task.yield() }

        try await library.mutateTranscript(for: id) { $0.segments[0].text = "the budget for spring" }
        await writer.release()

        #expect(try await run.value.text == "about the budget for spring")
        let kept = try await stored(id)
        #expect(kept.segments[0].text == "the budget for spring")
        #expect(kept.summary?.text == "about the budget for spring")
    }

    @Test("a speaker named meanwhile keeps the name, and what is left to do goes by it", .timeLimit(.minutes(1)))
    func renamedMeanwhile() async throws {
        let id = try await add()
        let writer = Writer(), runs = runs(writer)
        let run = runs.start(for: id)
        while await writer.asked.isEmpty { await Task.yield() }

        try await library.mutateTranscript(for: id) { $0 = $0.renamingSpeakers(["Anna": "Maria"]) }
        await writer.release()
        _ = try await run.value

        let kept = try await stored(id)
        #expect(kept.uniqueSpeakers == ["Maria"])
        #expect(kept.summary?.actionItems == ["Maria: call the printer"])
        #expect(await writer.asked.count == 1)
    }

    @Test("stopped halfway, or refused, it leaves the summary there was", .timeLimit(.minutes(1)), arguments: [true, false])
    func leavesTheOldOne(stopped: Bool) async throws {
        let id = try await add(summary: Summary(text: "the old one"))
        let writer = Writer(failure: ParolaError.modelNotFound("a model")), runs = runs(writer)
        let run = runs.start(for: id)
        while await writer.asked.isEmpty { await Task.yield() }

        if stopped { runs.stop(id) } else { await writer.release() }
        _ = await run.result

        #expect(!runs.isWriting(id))
        #expect((runs.failures[id] == nil) == stopped)
        #expect(try await stored(id).summary?.text == "the old one")
    }

    @Test("a long chat takes the summary there is, or the one being written, and never writes over it", .timeLimit(.minutes(1)))
    func chatSharesIt() async throws {
        let writer = Writer(), runs = runs(writer)
        let done = try await add(summary: Summary(text: "from the Mac"))
        #expect(try await runs.digest(for: done).text == "from the Mac")
        #expect(await writer.asked.isEmpty)

        let id = try await add()
        runs.start(for: id)
        async let digest = runs.digest(for: id)
        await writer.release()

        #expect(try await digest.text == "about the budget")
        #expect(await writer.asked.count == 1)
        #expect(try await stored(id).summary?.text == "about the budget")
    }
}
