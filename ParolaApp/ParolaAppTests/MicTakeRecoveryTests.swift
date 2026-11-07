import Foundation
import Testing
@testable import Parola
import ParolaCore
import ParolaTestSupport

/// A metered mic capture whose input the test takes away: it refuses to start, or ends by itself mid-take.
private actor LosingCapture: LiveAudioSource {
    nonisolated let levelMeter = LevelMeter()
    let file: URL
    private let startFailure: (any Error)?
    private var ends: (@Sendable () -> Void)?

    init(file: URL, startFailure: (any Error)? = nil) {
        self.file = file
        self.startFailure = startFailure
    }

    func start() async throws {
        if let startFailure { throw startFailure }
        levelMeter.record(0.5)
    }

    func prepare() async throws -> URL { file }
    func cancel() async { try? FileManager.default.removeItem(at: file) }
    func inFlightURL() async -> URL? { file }
    func whenCaptureEnds(_ handler: @escaping @Sendable () -> Void) async { ends = handler }

    func endByItself() { ends?() }
}

@MainActor
@Suite("A mic take that loses its input")
struct MicTakeRecoveryTests {
    @Test("a mic whose input macOS hands over at 0 Hz fails with the reason and a way to the Microphone pane")
    func unusableInputOffersThePane() async throws {
        let model = makeRecordingModel("mic-no-signal")
        model.useStreaming = false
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
        guard case .failed(let message)? = model.recording?.state else { return }
        #expect(message == FailureText.reason(FixedFailureText.microphoneSilent))
    }
}
