import Foundation
import Testing
@testable import Parola
import ParolaCore
import ParolaTestSupport

@MainActor
@Suite("Call end")
struct CallEndTests {
    private struct Rig {
        let model: AppModel
        let clock: TestClock
    }

    /// A model on a clock of its own, with a Zoom call in progress and a take recording it.
    private func makeRig(_ label: String, autoStop: Bool = false, byHand: Bool = false) async throws -> Rig {
        let clock = TestClock()
        let model = makeRecordingModel("call-end-\(label)", clock: clock)
        model.settings.useStreaming = false
        model.settings.meetingRecordsMicrophone = false
        model.settings.meetingAutoStop = autoStop
        model.meetingDetector.isEnabled = true
        try FileManager.default.createDirectory(at: model.inflightRecordingsURL, withIntermediateDirectories: true)
        let file = try makeTakeWAV("call-end", seconds: 1, in: model.inflightRecordingsURL, prefix: "parola-system")
        model.takeCaptureOverride = { _ in DeletingCapture(file: file) }
        model.meetingDetector.simulateStart(bundleID: "us.zoom.xos", host: nil)
        if byHand {
            model.startMeetingRecording()
        } else {
            model.startMeetingRecording(appName: model.meetingDetectedApp ?? "Zoom", automatically: true)
        }
        let recording = await waitUntil { model.recording?.state == .recording && model.liveSource != nil }
        #expect(recording)
        return Rig(model: model, clock: clock)
    }

    private func finish(_ rig: Rig) async {
        await rig.model.discardTake()
        await waitUntil { !rig.model.recordingActive }
    }

    @Test("the bound take's app ending its call raises the prompt, with no countdown")
    func endRaisesThePrompt() async throws {
        let rig = try await makeRig("raise")
        let take = try #require(rig.model.recording?.takeID)

        rig.model.meetingDetector.simulateEnd(bundleID: "us.zoom.xos", playing: true)

        let prompt = try #require(rig.model.callEndPrompt)
        #expect(prompt.takeID == take)
        #expect(prompt.callName == "Zoom")
        #expect(prompt.finishes == nil)
        #expect(rig.model.recording?.state == .recording, "asking stops nothing")
        await finish(rig)
    }

    @Test("a take bound to another app, or to none, gets nothing")
    func otherAppsAndPlainTakesGetNothing() async throws {
        let rig = try await makeRig("other")
        rig.model.meetingDetector.simulateStart(bundleID: "com.google.Chrome", host: "meet.google.com")
        rig.model.meetingDetector.simulateEnd(bundleID: "com.google.Chrome", playing: false)
        #expect(rig.model.callEndPrompt == nil)
        await finish(rig)

        let model = makeRecordingModel("call-end-plain")
        model.meetingDetector.isEnabled = true
        model.meetingDetector.simulateStart(bundleID: "us.zoom.xos", host: nil)
        try await startMeteredTake(model, source: .systemAudio)
        #expect(model.activeTake?.callApp == nil)

        model.meetingDetector.simulateEnd(bundleID: "us.zoom.xos", playing: false)
        #expect(model.callEndPrompt == nil)
        await model.discardTake()
        await waitUntil { !model.recordingActive }
    }

    /// A model with an app-only take on a Zoom call and no microphone track.
    private func makeAppOnlyModel(_ label: String) async throws -> AppModel {
        let model = makeRecordingModel("call-end-app-only-\(label)")
        model.settings.useStreaming = false
        model.settings.meetingRecordsMicrophone = false
        model.settings.meetingCaptureAppOnly = true
        model.meetingDetector.isEnabled = true
        try FileManager.default.createDirectory(at: model.inflightRecordingsURL, withIntermediateDirectories: true)
        let file = try makeTakeWAV("call-end", seconds: 1, in: model.inflightRecordingsURL, prefix: "parola-system")
        model.takeCaptureOverride = { _ in DeletingCapture(file: file) }
        model.meetingDetector.simulateStart(bundleID: "us.zoom.xos", host: nil)
        model.startMeetingRecording()
        let recording = await waitUntil { model.recording?.state == .recording && model.liveSource != nil }
        #expect(recording)
        return model
    }

    @Test("an app-only take with no microphone gets no question when its app quits, and still asks when the call only ends")
    func appOnlyTakeEndsWithItsApp() async throws {
        let quitting = try await makeAppOnlyModel("quit")
        #expect(quitting.activeTake?.captureTargets == ["us.zoom.xos"])
        quitting.meetingDetector.simulateQuit(bundleID: "us.zoom.xos")
        #expect(quitting.callEndPrompt == nil, "the take is already ending by itself")
        await quitting.discardTake()
        await waitUntil { !quitting.recordingActive }

        let ending = try await makeAppOnlyModel("end")
        ending.meetingDetector.simulateEnd(bundleID: "us.zoom.xos", playing: true)
        #expect(ending.callEndPrompt != nil, "the app is still open, so nothing else notices that the call ended")
        await ending.discardTake()
        await waitUntil { !ending.recordingActive }
    }

    @Test("a rejoin withdraws the prompt, and the next end asks again")
    func rejoinWithdraws() async throws {
        let rig = try await makeRig("rejoin")
        rig.model.meetingDetector.simulateEnd(bundleID: "us.zoom.xos", playing: true)
        #expect(rig.model.callEndPrompt != nil)

        rig.model.meetingDetector.simulateStart(bundleID: "us.zoom.xos", host: nil)
        #expect(rig.model.callEndPrompt == nil)
        #expect(rig.model.recording?.state == .recording)

        rig.model.meetingDetector.simulateEnd(bundleID: "us.zoom.xos", playing: true)
        #expect(rig.model.callEndPrompt != nil)
        await finish(rig)
    }

    @Test("Keep Recording leaves the take running, and the app's next end asks again")
    func keepRecordingAsksAgainLater() async throws {
        let rig = try await makeRig("keep")
        rig.model.meetingDetector.simulateEnd(bundleID: "us.zoom.xos", playing: true)

        TakeRemote.keepRecording(rig.model)
        #expect(rig.model.callEndPrompt == nil)
        #expect(rig.model.recording?.state == .recording)

        rig.model.meetingDetector.simulateStart(bundleID: "us.zoom.xos", host: nil)
        rig.model.meetingDetector.simulateEnd(bundleID: "us.zoom.xos", playing: true)
        #expect(rig.model.callEndPrompt != nil, "the take keeps its app, so the app's next end asks again")
        await finish(rig)
    }

    @Test("the prompt goes with its take, and with detection")
    func promptGoesWithItsTake() async throws {
        let rig = try await makeRig("goes")
        rig.model.meetingDetector.simulateEnd(bundleID: "us.zoom.xos", playing: true)
        #expect(rig.model.callEndPrompt != nil)
        await rig.model.discardTake()
        #expect(rig.model.callEndPrompt == nil, "a take that ends by any hand takes the question away")
        await waitUntil { !rig.model.recordingActive }

        let second = try await makeRig("goes-off")
        second.model.meetingDetector.simulateEnd(bundleID: "us.zoom.xos", playing: true)
        #expect(second.model.callEndPrompt != nil)
        second.model.meetingDetector.isEnabled = false
        #expect(second.model.callEndPrompt == nil)
        await finish(second)
    }

    @Test("auto-stop off never stops the take, whatever the end")
    func autoStopOffNeverStops() async throws {
        let rig = try await makeRig("off", autoStop: false)
        rig.model.meetingDetector.simulateEnd(bundleID: "us.zoom.xos", playing: false)

        rig.clock.advance(by: .seconds(60))
        await settle()

        #expect(rig.model.recording?.state == .recording)
        #expect(rig.model.callEndPrompt?.finishes == nil)
        await finish(rig)
    }

    @Test("a take started by hand never counts down, even with auto-stop on and a quiet end")
    func handStartedTakeNeverAutoStops() async throws {
        let rig = try await makeRig("hand", autoStop: true, byHand: true)
        rig.model.meetingDetector.simulateEnd(bundleID: "us.zoom.xos", playing: false)
        #expect(rig.model.callEndPrompt != nil)
        #expect(rig.model.callEndPrompt?.finishes == nil)
        rig.clock.advance(by: .seconds(60))
        await settle()
        #expect(rig.model.recording?.state == .recording)
        await finish(rig)
    }

    @Test("an end that isn't quiet gets the plain prompt even with auto-stop on, and Keep Recording cancels a countdown")
    func noCountdownWhenTheAppStillPlays() async throws {
        let rig = try await makeRig("loud", autoStop: true)
        rig.model.meetingDetector.simulateEnd(bundleID: "us.zoom.xos", playing: true)
        #expect(rig.model.callEndPrompt != nil)
        #expect(rig.model.callEndPrompt?.finishes == nil)
        rig.clock.advance(by: .seconds(60))
        await settle()
        #expect(rig.model.recording?.state == .recording)

        TakeRemote.keepRecording(rig.model)
        rig.model.meetingDetector.simulateStart(bundleID: "us.zoom.xos", host: nil)
        let sleepers = rig.clock.sleeperCount
        rig.model.meetingDetector.simulateEnd(bundleID: "us.zoom.xos", playing: false)
        #expect(rig.model.callEndPrompt?.finishes != nil)
        await waitUntil { rig.clock.sleeperCount > sleepers }
        TakeRemote.keepRecording(rig.model)
        rig.clock.advance(by: .seconds(30))
        await settle()
        #expect(rig.model.recording?.state == .recording, "kept, so the countdown never fires")
        await finish(rig)
    }
}

@MainActor
@Suite("Call end on the surfaces")
struct CallEndSurfaceTests {
    private func take() -> RecordingSession {
        var take = RecordingSession(
            takeID: 1, source: .systemAudio, category: .meeting, title: "Riunione", isStreaming: false, arming: .startingCapture
        )
        take.markCapturing(at: Date())
        return take
    }

    @Test("the status item's menu opens with the call-ended line, then Finish and Keep Recording, then the usual controls")
    func statusItemLeadsWithTheQuestion() {
        let prompt = CallEndPrompt(takeID: 1, callName: "Zoom", takeTitle: "Riunione", finishes: nil)

        let face = RecordingStatusItem.face(for: take(), now: Date(), callEnd: prompt)

        #expect(face.callEnded)
        #expect(face.notice == "Call ended")
        #expect(face.controls.prefix(2).map(\.title) == ["Finish Recording", "Keep Recording"])
        #expect(face.controls.map(\.title).contains("Stop Recording"))
        #expect(!RecordingStatusItem.face(for: take(), now: Date()).callEnded)
    }

    @Test("a countdown reads as the seconds left, rounded up, and never below zero")
    func countdownReadsAsSecondsLeft() {
        let now = Date()
        let prompt = CallEndPrompt(takeID: 1, callName: "Zoom", takeTitle: "Riunione", finishes: now.addingTimeInterval(7.9))

        #expect(TakeRemote.callEndLine(prompt, at: now) == "Finishing in 8 s")
        #expect(TakeRemote.callEndLine(prompt, at: now.addingTimeInterval(7.2)) == "Finishing in 1 s")
        #expect(TakeRemote.secondsLeft(until: now, at: now.addingTimeInterval(3)) == 0)
        let face = RecordingStatusItem.face(for: take(), now: now, callEnd: prompt)
        #expect(face.notice == "Finishing in 8 s")
    }

    @Test("VoiceOver hears the question once, when it appears")
    func announcerSaysItOnce() {
        let prompt = CallEndPrompt(takeID: 1, callName: "Zoom", takeTitle: "Riunione", finishes: nil)
        let before = TakeAnnouncer.Moment(takeID: 1, take: .recording)
        var after = before
        after.callEnd = prompt

        #expect(TakeAnnouncer.lines(from: before, to: after).map(\.text) == ["Call ended. Finish recording?"])
        #expect(TakeAnnouncer.lines(from: after, to: after).isEmpty)
    }
}

extension TranscriberMockSuites {
    @MainActor
    @Suite("Call end stops the take", .serialized)
    struct CallEndStopTests {
        private func makeRig(_ label: String, autoStop: Bool) async throws -> (model: AppModel, clock: TestClock) {
            let clock = TestClock()
            let model = makeRecordingModel("call-end-stop-\(label)", clock: clock)
            model.settings.useStreaming = false
            model.settings.meetingRecordsMicrophone = false
            model.settings.meetingAutoStop = autoStop
            model.meetingDetector.isEnabled = true
            try FileManager.default.createDirectory(at: model.inflightRecordingsURL, withIntermediateDirectories: true)
            let file = try makeTakeWAV("call-end", seconds: 1, in: model.inflightRecordingsURL, prefix: "parola-system")
            model.takeCaptureOverride = { _ in DeletingCapture(file: file) }
            model.meetingDetector.simulateStart(bundleID: "us.zoom.xos", host: nil)
            model.startMeetingRecording(appName: model.meetingDetectedApp ?? "Zoom", automatically: true)
            let recording = await waitUntil { model.recording?.state == .recording && model.liveSource != nil }
            #expect(recording)
            return (model, clock)
        }

        @Test("Finish stops the take the question was about")
        func finishStops() async throws {
            try await withMocksCleared(.transcriber) {
                await installMockTranscriber(segments: [(0, 1, "Hello there.")])
                let (model, _) = try await makeRig("finish", autoStop: false)
                model.meetingDetector.simulateEnd(bundleID: "us.zoom.xos", playing: true)
                #expect(model.callEndPrompt != nil)

                TakeRemote.finish(model)

                #expect(model.callEndPrompt == nil)
                let stopped = await waitUntil { model.recording?.state != .recording }
                #expect(stopped)
                _ = await landedEntry(model)
            }
        }

        @Test("auto-stop on a quiet end counts 10 s on the model's clock, then finishes the take")
        func quietEndCountsDown() async throws {
            try await withMocksCleared(.transcriber) {
                await installMockTranscriber(segments: [(0, 1, "Hello there.")])
                let (model, clock) = try await makeRig("quiet", autoStop: true)
                let sleepers = clock.sleeperCount
                model.meetingDetector.simulateEnd(bundleID: "us.zoom.xos", playing: false)
                #expect(model.callEndPrompt?.finishes != nil)
                let counting = await waitUntil { clock.sleeperCount > sleepers }
                #expect(counting)

                clock.advance(by: .seconds(9))
                await settle()
                #expect(model.recording?.state == .recording, "still recording at 9 s")
                #expect(model.callEndPrompt != nil)

                clock.advance(by: .seconds(1))
                let finished = await waitUntil { model.recording?.state != .recording }
                #expect(finished, "finishing at 10 s")
                #expect(model.callEndPrompt == nil)
                _ = await landedEntry(model)
            }
        }
    }
}
