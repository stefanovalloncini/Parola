import Foundation
import os
import Testing
@testable import Parola
import ParolaCore

private final class ProbeSession: StreamingTranscriber {
    struct Calls: Sendable {
        var started = false
        var pauses: [Bool] = []
        var stops = 0
        var cancels = 0
    }

    let calls = OSAllocatedUnfairLock(initialState: Calls())
    private let continuation = OSAllocatedUnfairLock<AsyncStream<StreamingEvent>.Continuation?>(initialState: nil)
    private let transcript: Transcript

    init(transcript: Transcript) {
        self.transcript = transcript
    }

    func start(
        options: TranscriptionOptions,
        speakerLabeler: (any StreamingSpeakerLabeler)?,
        downloadProgress: (@Sendable (Double) -> Void)?
    ) async throws -> AsyncStream<StreamingEvent> {
        let (stream, continuation) = AsyncStream.makeStream(of: StreamingEvent.self)
        self.continuation.withLock { $0 = continuation }
        calls.withLock { $0.started = true }
        return stream
    }

    func setPaused(_ paused: Bool) async {
        calls.withLock { $0.pauses.append(paused) }
    }

    func stop() async {
        calls.withLock { $0.stops += 1 }
        continuation.withLock { continuation in
            continuation?.yield(.finished(transcript))
            continuation?.finish()
        }
    }

    func cancel() async {
        calls.withLock { $0.cancels += 1 }
        continuation.withLock { $0?.finish() }
    }

    func currentModel() async -> String? { nil }
}

@Suite("Recording screen")
@MainActor
struct RecordingScreenTests {
    @Test("Discard asks first and only a confirmation discards")
    func discardAsksFirst() {
        var gate = RecordingDiscardGate()
        var discarded = 0

        gate.confirm { discarded += 1 }
        #expect(discarded == 0)

        gate.requestDiscard()
        #expect(gate.isConfirming)
        #expect(discarded == 0)

        gate.keep()
        gate.confirm { discarded += 1 }
        #expect(discarded == 0)
        #expect(!gate.isConfirming)

        gate.requestDiscard()
        gate.confirm { discarded += 1 }
        #expect(discarded == 1)
        #expect(!gate.isConfirming)
    }

    @Test("Stop while paused saves the take and never cancels it", .timeLimit(.minutes(1)))
    func stopWhilePausedSaves() async throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("parola-recording-screen-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        let library = LibraryStore(libraryURL: tmp)
        let settings = UserSettings(defaults: UserDefaults(suiteName: "test-\(UUID().uuidString)")!)
        let coordinator = TranscriptionCoordinator(library: library, settings: settings)
        let transcript = Transcript(
            segments: [TranscriptSegment(id: 0, start: 0, end: 1, text: "Kept.")],
            language: "en",
            modelName: "openai_whisper-tiny"
        )
        let session = ProbeSession(transcript: transcript)
        coordinator.makeStreamingSession = { session }
        coordinator.requestMicrophonePermission = { true }
        var saved: LibraryEntry?
        coordinator.onComplete = { saved = $0 }

        coordinator.startRecording()
        try await pollUntil { session.calls.withLock(\.started) }

        coordinator.setPaused(true)
        #expect(coordinator.isPaused)
        try await pollUntil { session.calls.withLock(\.pauses) == [true] }

        coordinator.stopRecording()
        #expect(!coordinator.isPaused)
        try await pollUntil { saved != nil }

        let calls = session.calls.withLock { $0 }
        #expect(calls.pauses == [true, false])
        #expect(calls.stops == 1)
        #expect(calls.cancels == 0)
        #expect(await library.list().count == 1)
    }
}
