import AppKit
import Foundation
import Testing
@testable import Parola
import ParolaTestSupport

/// Stands in for the window server: an unpinned panel isn't on a full-screen Space.
@MainActor
private final class SpaceStub {
    var fullScreen = false
    let center = NotificationCenter()

    func switchSpace(fullScreen: Bool) {
        self.fullScreen = fullScreen
        center.post(name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
    }
}

@MainActor
private struct SpaceRig {
    let model: AppModel
    let space: SpaceStub
    let panel: LiveTranscriptPanel
    let pill: RecordingPill
    let audio: URL

    init(_ label: String, fullScreen: Bool = false) throws {
        audio = try tempWAV(label)
        let model = makeRecordingModel(label)
        model.liveTranscriptKeepOnTop = false
        let space = SpaceStub()
        space.fullScreen = fullScreen
        panel = LiveTranscriptPanel(makesPanel: false, workspace: space.center) { !space.fullScreen || model.liveTranscriptPinned }
        panel.bind(model, appActive: false)
        pill = RecordingPill(makesPanel: false, appIsActive: { false })
        pill.bind(model, appActive: false)
        self.model = model
        self.space = space
    }

    func startLiveTake() {
        model.installTestTake(source: .microphone, liveSource: StubSource(url: audio))
        model.updateSession(of: model.recording?.takeID) { $0.hasLiveText = true }
    }

    func close() {
        model.endTestTake()
        try? FileManager.default.removeItem(at: audio)
    }
}

@MainActor
@Suite("Live transcript panel and Spaces", .serialized)
struct LiveTranscriptSpaceTests {
    @Test("only a pinned panel may join a full-screen Space")
    func pinDecidesFullScreen() {
        #expect(LiveTranscriptPanel.collectionBehavior(pinned: true).contains(.fullScreenAuxiliary))
        #expect(!LiveTranscriptPanel.collectionBehavior(pinned: false).contains(.fullScreenAuxiliary))
        #expect(LiveTranscriptPanel.collectionBehavior(pinned: false).contains(.canJoinAllSpaces))
    }

    @Test("unpinned, the pill stands in for the panel on a full-screen Space, and hands back on a desktop")
    func pillStandsInOffTheSpace() async throws {
        let rig = try SpaceRig("space-handover")
        defer { rig.close() }
        rig.startLiveTake()
        let up = await waitUntil { rig.panel.isShown && rig.model.liveTranscriptPanelShown && !rig.pill.isShown }
        #expect(up)

        rig.space.switchSpace(fullScreen: true)
        let handed = await waitUntil { !rig.model.liveTranscriptPanelShown && rig.pill.isShown }
        #expect(handed)
        #expect(rig.panel.isShown, "the panel stays ordered in; only the Space keeps it out of sight")

        rig.space.switchSpace(fullScreen: false)
        let back = await waitUntil { rig.model.liveTranscriptPanelShown && !rig.pill.isShown }
        #expect(back)
    }

    @Test("opened where it can't be seen, the panel is pinned for this take only, and the pin button drops that pin")
    func takePin() async throws {
        let rig = try SpaceRig("space-take-pin", fullScreen: true)
        defer { rig.close() }
        rig.startLiveTake()
        let aside = await waitUntil { rig.panel.isShown && !rig.model.liveTranscriptPanelShown && rig.pill.isShown }
        #expect(aside)

        rig.model.showLiveTranscript()
        #expect(rig.model.liveTranscriptPinned)
        #expect(!rig.model.liveTranscriptKeepOnTop)
        #expect(rig.model.defaults.object(forKey: SettingKey.liveTranscriptKeepOnTop.rawValue) as? Bool == false)
        let pinned = await waitUntil { rig.model.liveTranscriptPanelShown && !rig.pill.isShown }
        #expect(pinned)

        rig.model.toggleLiveTranscriptPin()
        #expect(!rig.model.liveTranscriptPinned)
        #expect(rig.model.liveTranscriptTakePin == nil)
        #expect(!rig.model.liveTranscriptKeepOnTop)
        let unpinned = await waitUntil { !rig.model.liveTranscriptPanelShown && rig.pill.isShown }
        #expect(unpinned)

        rig.space.switchSpace(fullScreen: false)
        let desk = await waitUntil { rig.model.liveTranscriptPanelShown }
        #expect(desk)
        rig.model.closeLiveTranscript()
        rig.model.showLiveTranscript()
        #expect(!rig.model.liveTranscriptPinned, "on a desktop Space the panel can be seen unpinned, so nothing is pinned")
    }

    @Test("the take's end clears its pin and stops watching Spaces; the next take starts unpinned")
    func takeEndTearsDown() async throws {
        let rig = try SpaceRig("space-teardown", fullScreen: true)
        defer { rig.close() }
        rig.startLiveTake()
        _ = await waitUntil { rig.panel.isShown }
        rig.model.showLiveTranscript()
        #expect(rig.model.liveTranscriptTakePin != nil)
        #expect(rig.panel.watchesSpaces)

        rig.model.endTestTake()
        let down = await waitUntil { !rig.panel.isShown && !rig.panel.watchesSpaces }
        #expect(down)
        #expect(rig.model.liveTranscriptTakePin == nil)
        #expect(!rig.model.liveTranscriptPanelShown)

        rig.startLiveTake()
        let next = await waitUntil { rig.panel.isShown }
        #expect(next)
        #expect(!rig.model.liveTranscriptPinned)
        #expect(!rig.model.liveTranscriptPanelShown)
    }
}
