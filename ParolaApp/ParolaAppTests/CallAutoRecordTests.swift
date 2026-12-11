import Foundation
import Testing
@testable import Parola
import ParolaCore
import ParolaTestSupport

@MainActor
@Suite("Auto-record a call")
struct CallAutoRecordTests {
    private func makeModel(_ label: String, autoRecord: Bool = true) throws -> AppModel {
        let model = makeRecordingModel("call-auto-\(label)")
        model.settings.useStreaming = false
        model.settings.meetingRecordsMicrophone = false
        model.settings.meetingAutoRecord = autoRecord
        model.meetingDetector.isEnabled = true
        try FileManager.default.createDirectory(at: model.inflightRecordingsURL, withIntermediateDirectories: true)
        let file = try makeTakeWAV("auto", seconds: 1, in: model.inflightRecordingsURL, prefix: "parola-system")
        model.takeCaptureOverride = { _ in DeletingCapture(file: file) }
        return model
    }

    @Test("a call that starts begins one meeting take bound to its app, with no prompt")
    func callStartBeginsATake() async throws {
        let model = try makeModel("start")

        model.meetingDetector.simulateStart(bundleID: "us.zoom.xos", host: nil)
        let recording = await waitUntil { model.recording?.state == .recording }

        #expect(recording)
        #expect(model.activeTake?.category == .meeting)
        #expect(model.activeTake?.source == .systemAudio)
        #expect(model.activeTake?.callApp == "us.zoom.xos")
        #expect(model.meetingDetectedApp == nil, "it records without asking")
        #expect(model.autoRecordedTake?.takeID == model.activeTake?.id)
        await model.discardTake()
        await waitUntil { !model.recordingActive }
    }

    @Test("with a take already running, a call waits without asking and records once the take is over")
    func runningTakeIsLeftAlone() async throws {
        let model = try makeModel("busy")
        try await startMeteredTake(model, source: .microphone)
        let take = model.recording?.takeID

        model.meetingDetector.simulateStart(bundleID: "us.zoom.xos", host: nil)
        await settle()

        #expect(model.recording?.takeID == take)
        #expect(model.activeTake?.callApp == nil)
        #expect(model.meetingDetectedApp == nil)
        #expect(model.autoRecordedTake == nil)
        await model.discardTake()
        let recorded = await waitUntil { model.activeTake?.callApp == "us.zoom.xos" && model.recording?.state == .recording }
        #expect(recorded, "once the take is over, the call records as a fresh one does")
        await model.discardTake()
        await waitUntil { !model.recordingActive }
    }

    @Test("a take that ends during the call starts no other, because only a call's start records")
    func endingATakeIsNotUndone() async throws {
        let model = try makeModel("ended")
        model.meetingDetector.simulateStart(bundleID: "us.zoom.xos", host: nil)
        await waitUntil { model.recording?.state == .recording }
        let take = model.recording?.takeID

        await model.discardTake()
        await waitUntil { !model.recordingActive }
        await settle()

        #expect(model.recording?.takeID != take || model.recording?.isRunning != true)
        #expect(!model.takeIsRunning)
        #expect(model.activeTake == nil)
    }

    @Test("with auto-record off the call is offered, as before")
    func offAsksInstead() async throws {
        let model = try makeModel("off", autoRecord: false)

        model.meetingDetector.simulateStart(bundleID: "us.zoom.xos", host: nil)
        await settle()

        #expect(model.meetingDetectedApp == "Zoom")
        #expect(model.recording == nil)
    }
}
