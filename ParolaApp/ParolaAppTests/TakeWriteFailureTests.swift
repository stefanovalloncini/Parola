import Foundation
import Testing
@testable import Parola
import ParolaCore
import ParolaTestSupport

@MainActor
@Suite("Take write failure")
struct TakeWriteFailureTests {
    @Test("a take whose file stops taking writes stops at once, says why, and keeps what was written", arguments: [
        FixedFailureText.recordingNotWritten, FixedFailureText.recordingDiskFull,
    ])
    func writeFailureStopsTheTake(reason: String) async throws {
        let model = makeRecordingModel("write-failure")
        model.settings.useStreaming = false
        try FileManager.default.createDirectory(at: model.inflightRecordingsURL, withIntermediateDirectories: true)
        let file = try makeTakeWAV("write-failure", seconds: 1, in: model.inflightRecordingsURL, prefix: "parola-mic")
        let capture = WriteFailingCapture(file: file)
        model.takeCaptureOverride = { _ in capture }
        model.startRecording(source: .microphone)
        let recording = await waitUntil { model.recording?.state == .recording && model.liveSource != nil }
        #expect(recording)

        await capture.failWrites(reason)
        let stopped = await waitUntil(timeoutMs: 5_000) { !model.takeIsRunning }
        #expect(stopped)
        #expect(model.takeStopReason == AppModel.writeFailedTakeMessage(for: reason))
        let entry = await landedEntry(model)
        #expect(entry != nil, "what was written lands in the library")
    }
}

extension TranscriberMockSuites {
    @MainActor
    @Suite("Live take write failure", .serialized)
    struct LiveTakeWriteFailureTests {
        private func startLiveTake(_ model: AppModel, writeFailure: String, audio: URL) async {
            MockStreamingTranscriberRegistry.shared.install(MockTranscriberResponse(
                segments: [TranscriptSegmentSeed(start: 0, end: 1, text: "said before the disk went away")],
                partials: ["said"], delayMs: 200, recordedAudio: audio, writeFailure: writeFailure
            ))
            model.settings.useStreaming = true
            await model.pinModel("openai_whisper-tiny")
            model.startRecording(source: .microphone)
        }

        @Test("a live take whose file stops taking writes stops at once, says why, and keeps what was written", .timeLimit(.minutes(1)))
        func writeFailureStopsTheLiveTake() async throws {
            let audio = try makeTakeWAV("live-write-failure", seconds: 1)
            defer { try? FileManager.default.removeItem(at: audio) }
            try await withMocksCleared(.streaming) {
                let model = makeRecordingModel("live-write-failure")
                await startLiveTake(model, writeFailure: FixedFailureText.recordingNotWritten, audio: audio)
                let recording = await waitUntil { model.recording?.state == .recording }
                #expect(recording)

                let stopped = await waitUntil(timeoutMs: 10_000) { !model.takeIsRunning }
                #expect(stopped)
                #expect(model.takeStopReason == AppModel.writeFailedTakeMessage(for: FixedFailureText.recordingNotWritten))
                let entry = try #require(await landedEntry(model))
                let stored = try await model.library.load(entry.id).document
                #expect(stored.transcript.text == "said before the disk went away")
                #expect(model.exportNotice?.message == AppModel.writeFailedTakeMessage(for: FixedFailureText.recordingNotWritten), "the landing keeps the notice that says why it stopped")
            }
        }
    }
}

/// A capture whose file the test can make stop taking writes; Stop then hands it back cut short.
private actor WriteFailingCapture: LiveAudioSource {
    nonisolated let levelMeter = LevelMeter()
    let file: URL
    private var writeFailed: (@Sendable (String) -> Void)?

    init(file: URL) { self.file = file }

    func start() async throws { levelMeter.record(0.5) }
    func prepare() async throws -> URL { throw CaptureInterrupted(url: file, reason: FixedFailureText.recordingNotWritten) }
    func cancel() async {}
    func inFlightURL() async -> URL? { file }
    func whenWriteFails(_ handler: @escaping @Sendable (String) -> Void) async { writeFailed = handler }

    func failWrites(_ reason: String) {
        writeFailed?(reason)
    }
}
