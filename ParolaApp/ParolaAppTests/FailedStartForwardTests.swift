import Foundation
import Testing
@testable import Parola
import ParolaCore
import ParolaTestSupport

@MainActor
@Suite("Failed start comes forward")
struct FailedStartForwardTests {
    private func makeModel(_ label: String, active: Bool, capture: @escaping @Sendable () -> any LiveAudioSource) -> (AppModel, Calls) {
        let model = makeRecordingModel("failed-start-\(label)")
        model.settings.useStreaming = false
        model.settings.meetingRecordsMicrophone = false
        model.appIsActive = { active }
        model.takeCaptureOverride = { _ in capture() }
        let calls = Calls()
        model.failedStartComesForward = { calls.count += 1 }
        return (model, calls)
    }

    @Test("a meeting that could not start while Parola was out of sight brings the window forward once, on its Stage")
    func meetingThatFailsComesForward() async {
        let (model, calls) = makeModel("meeting", active: false) { NoStartCapture() }
        model.startMeetingRecording()
        let failed = await waitUntil(timeoutMs: 5_000) { model.recording?.failureMessage != nil }
        #expect(failed)
        #expect(calls.count == 1)
        #expect(model.route == .recording)
    }

    @Test("nothing comes forward while Parola is in front, in a headless launch, for a microphone take, or for a take that started and was discarded")
    func otherCasesStayPut() async throws {
        let (inFront, inFrontCalls) = makeModel("in-front", active: true) { NoStartCapture() }
        inFront.startMeetingRecording()
        await waitUntil(timeoutMs: 5_000) { inFront.recording?.failureMessage != nil }
        #expect(inFrontCalls.count == 0)

        let (headless, headlessCalls) = makeModel("headless", active: false) { NoStartCapture() }
        headless.isHeadless = true
        headless.startMeetingRecording()
        await waitUntil(timeoutMs: 5_000) { headless.recording?.failureMessage != nil }
        #expect(headlessCalls.count == 0)

        let (mic, micCalls) = makeModel("mic", active: false) { NoStartCapture() }
        mic.startRecording(source: .microphone)
        await waitUntil(timeoutMs: 5_000) { mic.recording?.failureMessage != nil }
        #expect(micCalls.count == 0)

        let (started, startedCalls) = makeModel("started", active: false) { StubSource(url: URL(fileURLWithPath: "/dev/null")) }
        started.startMeetingRecording()
        await waitUntil(timeoutMs: 5_000) { started.takeIsRunning && started.liveSource != nil }
        await started.discardTake()
        await waitUntil { !started.recordingActive }
        #expect(startedCalls.count == 0)
    }
}

private struct NoStartCapture: LiveAudioSource {
    func start() async throws { throw SystemAudioDidNotStart() }
    func prepare() async throws -> URL { throw SystemAudioDidNotStart() }
    func cancel() async {}
}
