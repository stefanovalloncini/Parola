import Foundation
import Testing
@testable import Parola

@MainActor
@Suite("Recording pill controls")
struct RecordingPillControlsTests {
    @Test("the pointer over the pill brings Add Marker in beside Pause, enabled as the menu bar item's is")
    func markerSitsBesidePause() {
        let revealed = RecordingPillFace.controls(revealed: true, capturing: true, liveTranscript: true, hasMic: true, muted: false)
        #expect(revealed == [.expand, .marker, .pause, .mute, .stop])
        let resting = RecordingPillFace.controls(revealed: false, capturing: true, liveTranscript: true, hasMic: true, muted: false)
        #expect(resting == [.stop])
        let arming = RecordingPillFace.controls(revealed: true, capturing: false, liveTranscript: false, hasMic: true, muted: false)
        #expect(arming == [.stop], "a take that isn't capturing has nothing to mark, as the menu bar item's Add Marker says")

        var take = RecordingSession(takeID: 1, source: .microphone, category: .transcription, title: "Take", isStreaming: false, arming: .startingCapture)
        let armingMarker = RecordingStatusItem.controls(for: take).first { $0.title == "Add Marker" }
        #expect(armingMarker?.isEnabled == false)
        take.markCapturing(at: Date())
        let capturingMarker = RecordingStatusItem.controls(for: take).first { $0.title == "Add Marker" }
        #expect(capturingMarker?.isEnabled == true)
        #expect(StageControls.help(for: .mark) == "Add Marker (⌘B)")
    }

    @Test("a muted microphone stays on the pill with the pointer away; a take with no microphone has none")
    func muteStaysWhileMuted() {
        let muted = RecordingPillFace.controls(revealed: false, capturing: true, liveTranscript: false, hasMic: true, muted: true)
        #expect(muted == [.mute, .stop])
        let noMic = RecordingPillFace.controls(revealed: true, capturing: true, liveTranscript: false, hasMic: false, muted: false)
        #expect(noMic == [.marker, .pause, .stop])
    }
}
