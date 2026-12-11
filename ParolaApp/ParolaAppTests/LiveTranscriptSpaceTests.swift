import AppKit
import Foundation
import Testing
@testable import Parola
import ParolaTestSupport

/// Stands in for the window server: an unpinned panel isn't on a full-screen Space, and the sentinel says which kind of Space is in front.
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
        model.settings.liveTranscriptKeepOnTop = false
        let space = SpaceStub()
        space.fullScreen = fullScreen
        panel = LiveTranscriptPanel(
            makesPanel: false, workspace: space.center,
            spaceHolds: { !space.fullScreen || model.liveTranscriptPinned }, deskHolds: { !space.fullScreen }
        )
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
    @Test("only a pinned panel joins every Space, full-screen ones too; unpinned it keeps to one desktop Space")
    func pinDecidesFullScreen() {
        #expect(LiveTranscriptPanel.collectionBehavior(pinned: true) == [.canJoinAllSpaces, .fullScreenAuxiliary])
        #expect(LiveTranscriptPanel.collectionBehavior(pinned: false) == [])
    }

    @Test("unpinned, the panel is ordered in only while a desktop is in front; pinned, anywhere")
    func ordersInOnADesktop() {
        #expect(LiveTranscriptPanel.ordersIn(wanted: true, pinned: false, onDesktop: true))
        #expect(!LiveTranscriptPanel.ordersIn(wanted: true, pinned: false, onDesktop: false))
        #expect(LiveTranscriptPanel.ordersIn(wanted: true, pinned: true, onDesktop: false))
        #expect(!LiveTranscriptPanel.ordersIn(wanted: false, pinned: true, onDesktop: true))
    }

    @Test("unpinned, the pill stands in for the panel on a full-screen Space, and hands back on a desktop")
    func pillStandsInOffTheSpace() async throws {
        let rig = try SpaceRig("space-handover")
        defer { rig.close() }
        rig.startLiveTake()
        let up = await waitUntil { rig.panel.isShown && rig.model.liveTranscriptPanelShown && !rig.pill.isShown }
        #expect(up)
        #expect(rig.model.liveTranscriptDesktopInFront() == true)

        rig.space.switchSpace(fullScreen: true)
        let handed = await waitUntil { !rig.panel.isShown && !rig.model.liveTranscriptPanelShown && rig.pill.isShown }
        #expect(handed, "ordered in over a full-screen app, the panel would land on its Space, so it goes out")
        #expect(rig.model.liveTranscriptDesktopInFront() == false)

        rig.space.switchSpace(fullScreen: false)
        let back = await waitUntil { rig.panel.isShown && rig.model.liveTranscriptPanelShown && !rig.pill.isShown }
        #expect(back)
    }

    @Test("a take whose panel would first come up over a full-screen app keeps it out until a desktop is in front")
    func firstShowWaitsForADesktop() async throws {
        let rig = try SpaceRig("space-first-show", fullScreen: true)
        defer { rig.close() }
        rig.startLiveTake()
        let pill = await waitUntil { rig.pill.isShown && rig.model.liveTranscriptTakeIsOn }
        #expect(pill)
        await settle(for: .milliseconds(500))
        #expect(!rig.panel.isShown)

        rig.space.switchSpace(fullScreen: false)
        let up = await waitUntil { rig.panel.isShown && rig.model.liveTranscriptPanelShown && !rig.pill.isShown }
        #expect(up)
    }

    @Test("opened over a full-screen app, the panel is pinned for this take only; unpinned there it goes out and the pill comes back")
    func takePin() async throws {
        let rig = try SpaceRig("space-take-pin", fullScreen: true)
        defer { rig.close() }
        rig.startLiveTake()
        let aside = await waitUntil { rig.pill.isShown && rig.model.liveTranscriptTakeIsOn }
        #expect(aside)

        rig.model.showLiveTranscript()
        #expect(rig.model.liveTranscriptPinned)
        #expect(!rig.model.settings.liveTranscriptKeepOnTop)
        #expect(rig.model.defaults.object(forKey: SettingKey.liveTranscriptKeepOnTop.rawValue) as? Bool == false)
        let pinned = await waitUntil { rig.panel.isShown && rig.model.liveTranscriptPanelShown && !rig.pill.isShown }
        #expect(pinned)

        rig.model.toggleLiveTranscriptPin()
        #expect(!rig.model.liveTranscriptPinned)
        #expect(rig.model.liveTranscriptTakePin == nil)
        #expect(!rig.model.settings.liveTranscriptKeepOnTop)
        let unpinned = await waitUntil { !rig.panel.isShown && !rig.model.liveTranscriptPanelShown && rig.pill.isShown }
        #expect(unpinned)

        rig.space.switchSpace(fullScreen: false)
        let desk = await waitUntil { rig.panel.isShown && rig.model.liveTranscriptPanelShown }
        #expect(desk)
        rig.model.closeLiveTranscript()
        rig.model.showLiveTranscript()
        #expect(!rig.model.liveTranscriptPinned, "on a desktop Space the panel can be seen unpinned, so nothing is pinned")
    }

    @Test("the take's end clears its pin and stops watching Spaces and the desktop; the next take starts unpinned")
    func takeEndTearsDown() async throws {
        let rig = try SpaceRig("space-teardown", fullScreen: true)
        defer { rig.close() }
        rig.startLiveTake()
        _ = await waitUntil { rig.pill.isShown && rig.model.liveTranscriptTakeIsOn }
        rig.model.showLiveTranscript()
        #expect(rig.model.liveTranscriptTakePin != nil)
        let up = await waitUntil { rig.panel.isShown }
        #expect(up)
        #expect(rig.panel.watchesSpaces)

        rig.model.endTestTake()
        let down = await waitUntil { !rig.panel.isShown && !rig.panel.watchesSpaces && !rig.panel.watchesDesktop }
        #expect(down)
        #expect(rig.model.liveTranscriptTakePin == nil)
        #expect(!rig.model.liveTranscriptPanelShown)
        #expect(rig.model.liveTranscriptDesktopInFront() == nil)

        rig.startLiveTake()
        let next = await waitUntil { rig.panel.watchesDesktop && rig.pill.isShown }
        #expect(next)
        #expect(!rig.model.liveTranscriptPinned)
        #expect(!rig.panel.isShown)
    }
}
