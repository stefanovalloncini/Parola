import Foundation
import Testing
@testable import Parola
import ParolaCore
import ParolaTestSupport

@MainActor
@Suite("Take write failure")
struct TakeWriteFailureTests {
    @Test("a take whose file stops taking writes stops at once, says why, and keeps what was written")
    func writeFailureStopsTheTake() async throws {
        let model = makeRecordingModel("write-failure")
        model.useStreaming = false
        try FileManager.default.createDirectory(at: model.inflightRecordingsURL, withIntermediateDirectories: true)
        let file = try makeTakeWAV("write-failure", seconds: 1, in: model.inflightRecordingsURL, prefix: "parola-mic")
        let capture = WriteFailingCapture(file: file)
        model.takeCaptureOverride = { _ in capture }
        model.startRecording(source: .microphone)
        let recording = await waitUntil { model.recording?.state == .recording && model.liveSource != nil }
        #expect(recording)

        await capture.failWrites(FixedFailureText.recordingDiskFull)
        await settle()
        #expect(model.takeIsRunning, "a full disk is the free-space watch's to stop")

        await capture.failWrites(FixedFailureText.recordingNotWritten)
        let stopped = await waitUntil(timeoutMs: 5_000) { !model.takeIsRunning }
        #expect(stopped)
        #expect(model.takeStopReason == AppModel.writeFailedTakeMessage())
        let entry = await landedEntry(model)
        #expect(entry != nil, "what was written lands in the library")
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
