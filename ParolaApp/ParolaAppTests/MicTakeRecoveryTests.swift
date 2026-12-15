import Foundation
import os
import Testing
@testable import Parola
import ParolaCore
import ParolaTestSupport

/// A metered mic capture whose input the test takes away: it refuses to start, or ends by itself mid-take.
private actor LosingCapture: LiveAudioSource {
    nonisolated let levelMeter = LevelMeter()
    let file: URL
    private let startFailure: (any Error)?
    private let restartHangs: Bool
    private var ends: (@Sendable () -> Void)?
    private var changes: (@Sendable (MicInputChange) -> Void)?
    private var heldRestart: CheckedContinuation<Void, Never>?

    init(file: URL, startFailure: (any Error)? = nil, restartHangs: Bool = false) {
        self.file = file
        self.startFailure = startFailure
        self.restartHangs = restartHangs
    }

    func start() async throws {
        if let startFailure { throw startFailure }
        levelMeter.record(0.5)
    }

    func prepare() async throws -> URL { file }
    func cancel() async { try? FileManager.default.removeItem(at: file) }
    func inFlightURL() async -> URL? { file }
    func whenCaptureEnds(_ handler: @escaping @Sendable () -> Void) async { ends = handler }
    func whenInputChanges(_ handler: @escaping @Sendable (MicInputChange) -> Void) async { changes = handler }

    func restartCapture() async throws {
        guard restartHangs else { return }
        await withCheckedContinuation { heldRestart = $0 }
    }

    func endByItself() { ends?() }
    func change(_ change: MicInputChange) { changes?(change) }

    /// Lets a hung restart return, as the HAL call finally does.
    func letRestartReturn() {
        heldRestart?.resume()
        heldRestart = nil
    }
}

@MainActor
@Suite("A mic take that loses its input")
struct MicTakeRecoveryTests {
    @Test("a mic whose input macOS hands over at 0 Hz fails with the reason and a way to the Microphone pane")
    func unusableInputOffersThePane() async throws {
        let model = makeRecordingModel("mic-no-signal")
        model.settings.useStreaming = false
        let file = try makeTakeWAV("no-signal", in: FileManager.default.temporaryDirectory, prefix: "parola-test")
        defer { try? FileManager.default.removeItem(at: file) }
        model.takeCaptureOverride = { _ in LosingCapture(file: file, startFailure: MicrophoneUnavailable(.noSignal)) }

        model.startRecording(source: .microphone)

        let failed = await waitUntil {
            guard case .failed = model.recording?.state else { return false }
            return true
        }
        #expect(failed)
        #expect(model.recording?.missingPermission == .microphone)
        #expect(model.recording?.permissionMayBeStale == true)
        guard case .failed(let message)? = model.recording?.state else { return }
        #expect(message == FailureText.reason(FixedFailureText.microphoneSilent))

        let runs = OSAllocatedUnfairLock<[[String]]>(initialState: [])
        var asked: [PrivacyService] = []
        model.privacyReset = PrivacyReset(bundleID: "app.parola.ParolaApp.dev") { arguments in
            runs.withLock { $0.append(arguments) }
            return true
        }
        model.privacyAsk = { asked.append($0) }
        await model.resetAndAskAgain(.microphone)
        #expect(runs.withLock { $0 } == [["reset", "Microphone", "app.parola.ParolaApp.dev"]])
        #expect(asked == [.microphone])
    }

    @Test("a mic with no input at all fails without offering to reset the permission")
    func missingInputOffersNoReset() async throws {
        let model = makeRecordingModel("mic-no-input")
        model.settings.useStreaming = false
        let file = try makeTakeWAV("no-input", in: FileManager.default.temporaryDirectory, prefix: "parola-test")
        defer { try? FileManager.default.removeItem(at: file) }
        model.takeCaptureOverride = { _ in LosingCapture(file: file, startFailure: MicrophoneUnavailable(.noInput)) }

        model.startRecording(source: .microphone)

        let failed = await waitUntil {
            guard case .failed = model.recording?.state else { return false }
            return true
        }
        #expect(failed)
        #expect(model.recording?.permissionMayBeStale == false)
    }

    @Test("a mic take whose input is gone for good stops, lands what it recorded, and says why")
    func lostInputLandsTheTake() async throws {
        try await withMocksCleared([.audioSource, .transcriber]) {
            await installMockTranscriber(segments: [(0, 1, "what was said before")])
            let model = makeRecordingModel("mic-lost")
            model.settings.useStreaming = false
            try FileManager.default.createDirectory(at: model.inflightRecordingsURL, withIntermediateDirectories: true)
            let file = try makeTakeWAV("lost", seconds: 1, in: model.inflightRecordingsURL, prefix: "parola-mic")
            let capture = LosingCapture(file: file)
            model.takeCaptureOverride = { _ in capture }
            model.startRecording(source: .microphone)
            let recording = await waitUntil { model.recording?.state == .recording && model.liveSource != nil }
            try #require(recording)

            await capture.endByItself()

            let notice = await waitForNotice(model)
            #expect(notice?.message == AppModel.micStoppedTakeMessage())
            #expect(model.takeStoppedOnItsOwn)
            let entry = try #require(await landedEntry(model))
            let audio = try await model.library.load(entry.id).document.audioURL
            #expect(audio != nil, "the audio up to the loss is kept")
            #expect(!model.recordingActive)
        }
    }

    /// A take on a metered capture the test holds, once its clock runs.
    private func startTake(_ model: AppModel, label: String, restartHangs: Bool = false) async throws -> LosingCapture {
        model.settings.useStreaming = false
        try FileManager.default.createDirectory(at: model.inflightRecordingsURL, withIntermediateDirectories: true)
        let file = try makeTakeWAV(label, seconds: 1, in: model.inflightRecordingsURL, prefix: "parola-mic")
        let capture = LosingCapture(file: file, restartHangs: restartHangs)
        model.takeCaptureOverride = { _ in capture }
        model.startRecording(source: .microphone)
        let recording = await waitUntil { model.recording?.state == .recording && model.liveSource != nil }
        try #require(recording)
        return capture
    }

    @Test("a mic take whose meter stops says the microphone stopped, not that the room is quiet")
    func stoppedMeterIsNotSilence() async throws {
        let model = makeRecordingModel("mic-stopped-meter")
        model.trackStallLimit = .milliseconds(200)
        _ = try await startTake(model, label: "stopped-meter")

        let warned = await waitUntil(timeoutMs: 10_000) { model.recordingTrackAlert == .micSendsNothing }
        #expect(warned)
        let take = try #require(model.recording)
        #expect(TakeRemote.warning(for: take, in: model)?.message == TrackAlert.micSendsNothing.message())
        await model.discardTake()
    }

    @Test("a take whose microphone switched input says so once and names the new input")
    func switchIsSaidOnce() async throws {
        let model = makeRecordingModel("mic-switched")
        let capture = try await startTake(model, label: "switched")

        await capture.change(.switched(to: "AirPods"))

        let said = await waitUntil { model.exportNotice?.message == AppModel.micInputMessage(for: .switched(to: "AirPods")) }
        #expect(said)
        #expect(model.recording?.device == "AirPods")
        #expect(model.exportNotice?.whileTakeRuns == true)
        await model.discardTake()
    }

    @Test("a microphone that doesn't come back after a wake stops the take at its deadline, and keeps what it recorded", .timeLimit(.minutes(1)))
    func wakeRestartHasADeadline() async throws {
        try await withMocksCleared([.audioSource, .transcriber]) {
            await installMockTranscriber(segments: [(0, 1, "before the sleep")])
            let model = makeRecordingModel("mic-wake-deadline")
            model.micRestartLimit = .milliseconds(200)
            let capture = try await startTake(model, label: "wake-deadline", restartHangs: true)

            model.systemWillSleep()
            await model.systemDidWake(asleepFor: 1)

            #expect(model.takeStopReason == AppModel.microphoneDidNotComeBackMessage())
            let entry = await landedEntry(model)
            #expect(entry != nil, "the take lands even though its restart never answered")
            await capture.letRestartReturn()
        }
    }
}
