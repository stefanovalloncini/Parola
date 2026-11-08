import Foundation
import os
import Testing
@testable import Parola
import ParolaCore
import ParolaDictation

/// A live session the test drives: its events go out when the test pushes them.
private final class PushedSession: StreamingTranscriber, @unchecked Sendable {
    // @unchecked: `continuation` is only touched under `lock`.
    private let lock = NSLock()
    private var continuation: AsyncStream<StreamingEvent>.Continuation?

    func start(
        options: TranscriptionOptions,
        speakerLabeler: (any StreamingSpeakerLabeler)?,
        downloadProgress: (@Sendable (Double) -> Void)?
    ) async throws -> AsyncStream<StreamingEvent> {
        let (stream, continuation) = AsyncStream.makeStream(of: StreamingEvent.self)
        lock.withLock { self.continuation = continuation }
        return stream
    }

    func push(_ event: StreamingEvent) {
        lock.withLock { continuation }?.yield(event)
    }

    func stop() async {
        lock.withLock { continuation }?.finish()
    }

    func cancel() async {
        lock.withLock { continuation }?.finish()
    }

    func currentModel() async -> String? { nil }
}

@MainActor
@Suite("Dictation and the live loop's waiting line")
struct DictationWaitingPlaceholderTests {
    private func recorder(on session: PushedSession) -> MicDictationRecorder {
        MicDictationRecorder(
            model: "openai_whisper-large-v3_turbo", language: nil, streamingEnabled: true,
            makeStreamingSession: { session }, warmFallbackModel: { _ in }
        )
    }

    @Test("a pause after the words leaves the waiting line out of what is inserted", .timeLimit(.minutes(1)))
    func pauseAfterWordsInsertsOnlyTheWords() async throws {
        let session = PushedSession()
        let recorder = recorder(on: session)
        try await recorder.start()

        session.push(.confirmed(TranscriptSegment(id: 0, start: 0, end: 1, text: "Hello there.")))
        session.push(.partial(text: LiveCaptionsState.waitingPlaceholder))

        let take = try await recorder.stopCapture()
        let inserted = try await take.finalize()
        #expect(inserted == "Hello there.")
    }

    @Test("a take that never heard a word inserts nothing, not the waiting line", .timeLimit(.minutes(1)))
    func silentTakeInsertsNothing() async throws {
        let session = PushedSession()
        let recorder = recorder(on: session)
        try await recorder.start()

        session.push(.partial(text: LiveCaptionsState.waitingPlaceholder))

        let take = try await recorder.stopCapture()
        let inserted = try await take.finalize()
        #expect(inserted == "")
    }

    @Test("the HUD's words never carry the waiting line", .timeLimit(.minutes(1)))
    func hudNeverShowsTheWaitingLine() async throws {
        let session = PushedSession()
        let recorder = recorder(on: session)
        let shown = OSAllocatedUnfairLock<[String]>(initialState: [])
        try await recorder.start()
        let hud: any DictationRecorder = recorder
        let partials = await hud.partials()
        let reader = Task.detached { for await text in partials { shown.withLock { $0.append(text) } } }

        session.push(.confirmed(TranscriptSegment(id: 0, start: 0, end: 1, text: "Hello there.")))
        session.push(.partial(text: LiveCaptionsState.waitingPlaceholder))
        session.push(.partial(text: "and more"))

        await waitUntil(timeoutMs: 5_000) { shown.withLock { $0.last } == "Hello there. and more" }
        let seen = shown.withLock { $0 }
        #expect(!seen.contains { $0.contains(LiveCaptionsState.waitingPlaceholder) }, "the HUD showed \(seen)")
        reader.cancel()
        await recorder.stopAndDiscard()
    }
}
