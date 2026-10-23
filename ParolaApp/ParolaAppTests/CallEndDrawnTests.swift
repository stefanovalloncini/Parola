import Foundation
import Testing
@testable import Parola
import ParolaCore
import ParolaTestSupport

@MainActor
@Suite("Call end, drawn", .serialized)
struct CallEndDrawnTests {
    @Test("the Stage, the pill and the menu bar item all draw the question while the take records, and an answer clears them")
    func surfacesDrawAndAnswer() async throws {
        let audio = try tempWAV("call-end-drawn")
        defer { try? FileManager.default.removeItem(at: audio) }
        let model = makeRecordingModel("call-end-drawn")
        let item = RecordingStatusItem(statusBar: nil, appIsActive: { false })
        item.bind(model)
        model.meetingDetector.isEnabled = true
        model.installTestTake(source: .systemAudio, liveSource: StubSource(url: audio), callApp: "us.zoom.xos")
        defer { model.endTestTake() }
        let take = try #require(model.recording)
        let pill = HostedWindow(RecordingPillFace(model: model, isOnScreen: false, onShowParola: {}, onStop: { _ in }, onSize: { _ in }))
        defer { pill.close() }
        let stage = HostedWindow(
            StageFacts(take: take, isOnScreen: false).environment(model).frame(maxWidth: .infinity, maxHeight: .infinity),
            width: 900, height: 200
        )
        defer { stage.close() }
        func draws(_ window: HostedWindow, _ identifier: String) -> Bool {
            HostedAccessibility.elements(in: window.host).contains { $0.identifier?.hasSuffix(identifier) == true }
        }

        model.meetingDetector.simulateStart(bundleID: "us.zoom.xos", host: nil)
        model.meetingDetector.simulateEnd(bundleID: "us.zoom.xos", playing: true)

        let onStage = await waitUntil { draws(stage, "Stage.Button.Finish") && draws(stage, "Stage.Button.KeepRecording") }
        let onPill = await waitUntil { draws(pill, "Button.Finish") && draws(pill, "Button.KeepRecording") }
        let inMenu = await waitUntil { item.face?.callEnded == true }
        #expect(onStage)
        #expect(onPill)
        #expect(inMenu)
        #expect(HostedAccessibility.words(in: stage.host).contains("Call ended. Finish recording?"))

        HostedAccessibility.press(endingWith: "Stage.Button.KeepRecording", in: stage.host)

        let cleared = await waitUntil {
            model.callEndPrompt == nil && !draws(stage, "Stage.Button.Finish") && !draws(pill, "Button.Finish") && item.face?.callEnded == false
        }
        #expect(cleared)
        #expect(model.recording?.state == .recording, "Keep Recording keeps the take")
    }
}
