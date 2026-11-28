import Foundation
import os
import Testing
@testable import Parola
import ParolaCore
import ParolaDictation
import ParolaTestSupport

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

/// A streaming-off microphone the test takes away mid-take.
private actor DroppingMic: LiveAudioSource {
    nonisolated let levelMeter = LevelMeter()
    private var ends: (@Sendable () -> Void)?

    func start() async throws {}
    func prepare() async throws -> URL { URL(fileURLWithPath: "/dev/null") }
    func cancel() async {}
    func whenCaptureEnds(_ handler: @escaping @Sendable () -> Void) async { ends = handler }
    func endByItself() { ends?() }
}

@Suite("Dictation that loses its microphone")
struct DictationMicLossTests {
    @Test("a live dictation whose microphone goes away tells the coordinator at once, and its words so far still land", .timeLimit(.minutes(1)))
    func streamingTakeReportsTheLoss() async throws {
        let session = PushedSession()
        let recorder = MicDictationRecorder(
            model: "openai_whisper-large-v3_turbo", language: nil, streamingEnabled: true,
            makeStreamingSession: { session }, warmFallbackModel: { _ in }
        )
        let ended = OSAllocatedUnfairLock<String?>(initialState: nil)
        await recorder.whenTakeEnds { reason in ended.withLock { $0 = reason } }
        try await recorder.start()

        session.push(.confirmed(TranscriptSegment(id: 0, start: 0, end: 1, text: "what came before")))
        session.push(.failed(FixedFailureText.microphoneStoppedSending))

        let told = await waitUntil { ended.withLock { $0 } == FixedFailureText.microphoneStoppedSending }
        #expect(told)
        let take = try await recorder.stopCapture()
        #expect(try await take.finalize() == "what came before")
    }

    @Test("a streaming-off dictation whose microphone goes away tells the coordinator too", .timeLimit(.minutes(1)))
    func fallbackTakeReportsTheLoss() async throws {
        let mic = DroppingMic()
        let recorder = MicDictationRecorder(
            model: "openai_whisper-large-v3_turbo", language: nil, streamingEnabled: false,
            warmFallbackModel: { _ in }, makeFallbackSource: { _ in mic }
        )
        let ended = OSAllocatedUnfairLock<String?>(initialState: nil)
        await recorder.whenTakeEnds { reason in ended.withLock { $0 = reason } }
        try await recorder.start()

        await mic.endByItself()

        let told = await waitUntil { ended.withLock { $0 } == FixedFailureText.microphoneStoppedSending }
        #expect(told)
        await recorder.stopAndDiscard()
    }

    @Test("the HUD words the coordinator's own microphone line in the user's language")
    @MainActor
    func hudWordsTheLine() throws {
        let it = try #require(Bundle.main.path(forResource: "it", ofType: "lproj").flatMap(Bundle.init(path:)))
        #expect(DictationController.worded(.failed(FixedFailureText.dictationMicStoppedInserted), bundle: it)
            == .failed("Il microfono si è fermato; quello che hai detto prima è stato inserito."))
        #expect(DictationController.worded(.listening) == .listening)
    }
}
