import AppKit
import Foundation
import Testing
@testable import Parola
import ParolaTestSupport

@Suite("Live transcript over a full-screen app", .serialized)
struct LiveTranscriptFullScreenTests {
    @Test("unpinned, the panel steps aside over a full-screen app; pinned, or with none in front, it stays")
    func stepsAsideOnlyUnpinned() {
        #expect(LiveTranscriptPanel.stepsAside(keepOnTop: false, overFullScreen: true))
        #expect(!LiveTranscriptPanel.stepsAside(keepOnTop: true, overFullScreen: true))
        #expect(!LiveTranscriptPanel.stepsAside(keepOnTop: false, overFullScreen: false))
        #expect(!LiveTranscriptPanel.stepsAside(keepOnTop: true, overFullScreen: false))
    }

    @Test("a screen's full-screen bounds count from the top of the menu bar screen, whole or below the camera housing")
    func boundsFlipToTheWindowList() {
        let builtIn = NSRect(x: 0, y: 0, width: 1512, height: 982)
        #expect(FrontFullScreen.bounds(filling: builtIn, cameraHousing: 0, primaryHeight: 982) == [CGRect(x: 0, y: 0, width: 1512, height: 982)])
        #expect(FrontFullScreen.bounds(filling: builtIn, cameraHousing: 32, primaryHeight: 982)
            == [CGRect(x: 0, y: 0, width: 1512, height: 982), CGRect(x: 0, y: 32, width: 1512, height: 950)])
        let above = NSRect(x: 200, y: 982, width: 1920, height: 1080)
        #expect(FrontFullScreen.bounds(filling: above, cameraHousing: 0, primaryHeight: 982) == [CGRect(x: 200, y: -1080, width: 1920, height: 1080)])
    }

    @Test("only a normal window of the app in front that fills the screen counts, and never one of Parola's")
    func fills() {
        let screen = FrontFullScreen.bounds(filling: NSRect(x: 0, y: 0, width: 1512, height: 982), cameraHousing: 32, primaryHeight: 982)
        let full = FrontFullScreen.Window(ownerPID: 7, layer: 0, bounds: screen[0])
        let belowHousing = FrontFullScreen.Window(ownerPID: 7, layer: 0, bounds: screen[1])
        let small = FrontFullScreen.Window(ownerPID: 7, layer: 0, bounds: CGRect(x: 100, y: 100, width: 800, height: 600))
        let overlay = FrontFullScreen.Window(ownerPID: 7, layer: 25, bounds: screen[0])
        let behind = FrontFullScreen.Window(ownerPID: 9, layer: 0, bounds: screen[0])

        #expect(FrontFullScreen.fills(screen, frontPID: 7, ownPID: 1, windows: [small, full]))
        #expect(FrontFullScreen.fills(screen, frontPID: 7, ownPID: 1, windows: [belowHousing]))
        #expect(!FrontFullScreen.fills(screen, frontPID: 7, ownPID: 1, windows: [small, overlay, behind]))
        #expect(!FrontFullScreen.fills(screen, frontPID: 7, ownPID: 7, windows: [full]))
        #expect(!FrontFullScreen.fills(screen, frontPID: nil, ownPID: 1, windows: [full]))
    }

    @Test("asking for the panel over a full-screen app pins it; anywhere else the pin stays as it was")
    @MainActor
    func showingItThereKeepsItOnTop() throws {
        let audio = try tempWAV("live-full-screen")
        defer { try? FileManager.default.removeItem(at: audio) }
        let model = makeRecordingModel("live-full-screen")
        model.installTestTake(source: .microphone, liveSource: StubSource(url: audio))
        defer { model.endTestTake() }
        model.updateSession(of: model.recording?.takeID) { $0.hasLiveText = true }
        try #require(model.liveTranscriptTakeIsOn)
        model.liveTranscriptKeepOnTop = false

        model.showLiveTranscript()
        #expect(!model.liveTranscriptKeepOnTop)
        #expect(model.liveTranscriptOpenedByHand)

        model.closeLiveTranscript()
        model.liveTranscriptOverFullScreen = true
        model.toggleLiveTranscript()
        #expect(model.liveTranscriptKeepOnTop)
        #expect(model.liveTranscriptOpenedByHand)
        #expect(!model.liveTranscriptPanelClosed)
    }
}
