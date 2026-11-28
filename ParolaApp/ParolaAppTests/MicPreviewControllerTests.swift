import Foundation
import Testing
@testable import Parola
import ParolaCore

/// A capture whose start waits until the test lets it go, and which counts the cancels that reach it.
private actor SlowOpeningMic: LiveAudioSource {
    private var held: CheckedContinuation<Void, Never>?
    private var released = false
    private(set) var isOpening = false
    private(set) var cancels = 0

    func start() async throws {
        isOpening = true
        if !released { await withCheckedContinuation { held = $0 } }
    }

    func prepare() async throws -> URL { URL(fileURLWithPath: "/dev/null") }

    func cancel() async {
        cancels += 1
    }

    func letGo() {
        released = true
        held?.resume()
        held = nil
    }
}

@MainActor
@Suite("Microphone pane preview")
struct MicPreviewControllerTests {

    @Test("a stop while the preview is still opening reaches the capture", .timeLimit(.minutes(1)))
    func stopWhileOpeningCancelsTheCapture() async throws {
        let mic = SlowOpeningMic()
        let controller = MicPreviewController(source: mic)
        let opening = Task { try await controller.start() }
        await waitUntil { await mic.isOpening }

        await controller.stop()
        await mic.letGo()
        _ = try? await opening.value

        #expect(await mic.cancels == 1, "the preview capture was left open with nothing holding it")
    }
}
