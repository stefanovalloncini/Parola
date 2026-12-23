import AppKit
import Foundation
import SwiftUI
import Testing
@testable import Parola
import ParolaCore
import ParolaTestSupport

@MainActor
private final class KeyboardAtFold {
    var wasInSidebar: Bool?
}

@MainActor
@Suite("Stage sidebar")
struct StageSidebarTests {
    private func take(_ state: (inout RecordingSession) -> Void = { _ in }) -> RecordingSession {
        var session = RecordingSession(
            takeID: 1, source: .microphone, category: .transcription, title: "R", isStreaming: false, arming: .startingCapture
        )
        state(&session)
        return session
    }

    @Test("a take folds the sidebar away and gives it back")
    func foldsAndReturns() {
        let sidebar = MainSidebar(defaults: temporaryDefaults())
        sidebar.hold(true, animation: nil)
        #expect(sidebar.visibility == .detailOnly)
        sidebar.hold(false, animation: nil)
        #expect(sidebar.visibility == .automatic)
    }

    @Test("a sidebar hidden before the take stays hidden after it")
    func hiddenStaysHidden() {
        let sidebar = MainSidebar(defaults: temporaryDefaults())
        sidebar.userSet(.detailOnly)
        sidebar.hold(true, animation: nil)
        sidebar.hold(false, animation: nil)
        #expect(sidebar.visibility == .detailOnly)
    }

    @Test("a sidebar the user reopens during the take stays open when it ends")
    func reopenedStaysOpen() {
        let sidebar = MainSidebar(defaults: temporaryDefaults())
        sidebar.hold(true, animation: nil)
        sidebar.userSet(.all)
        #expect(sidebar.visibility == .all)
        sidebar.hold(false, animation: nil)
        #expect(sidebar.visibility == .all)
    }

    @Test("the split view repeating the fold back is not the user moving the sidebar")
    func echoIsNotAMove() {
        let sidebar = MainSidebar(defaults: temporaryDefaults())
        sidebar.hold(true, animation: nil)
        sidebar.userSet(.detailOnly)
        sidebar.hold(false, animation: nil)
        #expect(sidebar.visibility == .automatic)
    }

    @Test("a take that follows another keeps the sidebar folded and still knows how it was before the first")
    func takesInARow() {
        let sidebar = MainSidebar(defaults: temporaryDefaults())
        sidebar.userSet(.all)
        sidebar.hold(true, animation: nil)
        sidebar.hold(true, animation: nil)
        #expect(sidebar.visibility == .detailOnly)
        sidebar.hold(false, animation: nil)
        #expect(sidebar.visibility == .all)
    }

    @Test("a fold the window kept through a crash comes undone at the next launch")
    func foldOutlivesTheProcess() {
        let defaults = temporaryDefaults()
        let before = MainSidebar(defaults: defaults)
        before.hold(true, animation: nil)
        #expect(defaults.bool(forKey: MainSidebar.foldedByTakeKey))

        let relaunched = MainSidebar(defaults: defaults)
        relaunched.userSet(.detailOnly)
        relaunched.hold(false, animation: nil)
        #expect(relaunched.visibility == .all)
        #expect(!defaults.bool(forKey: MainSidebar.foldedByTakeKey))
    }

    @Test("a sidebar the user hid stays hidden at the next launch, and a take over it leaves no mark")
    func userFoldIsKept() {
        let defaults = temporaryDefaults()
        let sidebar = MainSidebar(defaults: defaults)
        sidebar.userSet(.detailOnly)
        sidebar.hold(true, animation: nil)
        #expect(!defaults.bool(forKey: MainSidebar.foldedByTakeKey))
        sidebar.hold(false, animation: nil)

        let relaunched = MainSidebar(defaults: defaults)
        relaunched.userSet(.detailOnly)
        relaunched.hold(false, animation: nil)
        #expect(relaunched.visibility == .detailOnly)
    }

    @Test("a sidebar the user moves during the take is theirs: a crash after it leaves it as they left it")
    func userMoveDropsTheMark() {
        let defaults = temporaryDefaults()
        let before = MainSidebar(defaults: defaults)
        before.hold(true, animation: nil)
        before.userSet(.all)
        before.userSet(.detailOnly)
        #expect(!defaults.bool(forKey: MainSidebar.foldedByTakeKey))

        let relaunched = MainSidebar(defaults: defaults)
        relaunched.userSet(.detailOnly)
        relaunched.hold(false, animation: nil)
        #expect(relaunched.visibility == .detailOnly)
    }

    @Test("a take that ends clears its mark")
    func releaseClearsTheMark() {
        let defaults = temporaryDefaults()
        let sidebar = MainSidebar(defaults: defaults)
        sidebar.hold(true, animation: nil)
        sidebar.hold(false, animation: nil)
        #expect(!defaults.bool(forKey: MainSidebar.foldedByTakeKey))
    }

    @Test("a take holds the sidebar while it runs and while it transcribes on its Stage, and lets go when it is let go, lands or fails")
    func holdsWhileTheTakeIsOn() {
        let start = Date()
        let arming = take()
        let recording = take { $0.markCapturing(at: start) }
        let paused = take { $0.markCapturing(at: start); $0.pause(at: start) }
        let transcribing = take { $0.markCapturing(at: start); $0.finish(at: start); $0.transcribing(progress: 0.5) }
        let landed = take { $0.land(entryID: "E") }
        let failed = take { $0.fail("The microphone stopped.") }
        #expect(!SidebarCollapsePolicy.holds(nil, stageShowsIt: false))
        #expect(SidebarCollapsePolicy.holds(arming, stageShowsIt: false))
        #expect(SidebarCollapsePolicy.holds(recording, stageShowsIt: false), "a take recording behind another page keeps it")
        #expect(SidebarCollapsePolicy.holds(paused, stageShowsIt: true))
        #expect(SidebarCollapsePolicy.holds(transcribing, stageShowsIt: true))
        #expect(!SidebarCollapsePolicy.holds(transcribing, stageShowsIt: false), "let go to its save")
        #expect(!SidebarCollapsePolicy.holds(landed, stageShowsIt: false))
        #expect(!SidebarCollapsePolicy.holds(failed, stageShowsIt: true))
    }

    @Test("the model's sidebar folds while the take's session runs and comes back once it is gone")
    func modelOwnsTheSidebar() {
        let model = makeRecordingModel("stage-sidebar")
        #expect(!SidebarCollapsePolicy.holds(in: model))
        model.installTestTake(source: .microphone)
        let holds = SidebarCollapsePolicy.holds(in: model)
        model.mainSidebar.hold(holds, animation: nil)
        #expect(model.mainSidebar.visibility == .detailOnly)
        model.endTestTake()
        model.mainSidebar.hold(SidebarCollapsePolicy.holds(in: model), animation: nil)
        #expect(model.mainSidebar.visibility == .automatic)
    }

    @Test("a Stage asked for while the detail column resizes comes up once the resize ends, unless another page was asked for meanwhile")
    func stageWaitsForTheColumn() {
        let model = makeRecordingModel("stage-waits")
        model.detailColumnResizes = true
        model.installTestTake(source: .microphone)
        #expect(model.route == .transcript)
        model.detailColumnResizes = false
        #expect(model.route == .recording)

        model.route = .transcript
        model.detailColumnResizes = true
        #expect(model.showStage())
        model.route = .statistics
        model.detailColumnResizes = false
        #expect(model.route == .statistics)
        model.endTestTake()
    }

    @Test("a take takes the keyboard off the sidebar before folding it")
    func keyboardLeavesBeforeTheFold() async throws {
        let model = makeRecordingModel("stage-keyboard")
        model.libraryLoaded = true
        let hosted = HostedWindow(ContentView().environment(model), toolbar: true, fullSizeContent: true)
        defer { hosted.close() }
        func lists(in view: NSView) -> [NSView] { (view is NSTableView ? [view] : []) + view.subviews.flatMap(lists) }
        let list = try #require(lists(in: hosted.host).first(where: SidebarKeyboard.isInSidebar))
        #expect(hosted.window.makeFirstResponder(list))

        let seen = KeyboardAtFold()
        withObservationTracking { _ = model.mainSidebar.visibility } onChange: {
            MainActor.assumeIsolated { seen.wasInSidebar = hosted.window.firstResponder === list }
        }
        model.installTestTake(source: .microphone)
        defer { model.endTestTake() }
        let folded = await waitUntil { model.mainSidebar.visibility == .detailOnly }
        #expect(folded)
        #expect(seen.wasInSidebar == false)
    }

    @Test("the sidebar folds once the Stage is on screen, not on a timer from the take's start, and returns when the take ends")
    func foldsOnceTheStageShows() async throws {
        let model = makeRecordingModel("stage-fold-order")
        let wav = try tempWAV("fold")
        defer { try? FileManager.default.removeItem(at: wav) }
        model.mainSidebar.userSet(.all)
        model.installTestTake(source: .systemAudio, liveSource: StubSource(url: wav))
        let window = HostedWindow(Color.clear.modifier(TakeSidebarRelease()).environment(model))
        defer { window.close() }
        await settle(for: .milliseconds(600))
        #expect(model.mainSidebar.visibility == .all)

        let take = try #require(model.recording)
        let stage = HostedWindow(StagePage(take: take).environment(model))
        defer { stage.close() }
        let folded = await waitUntil { model.mainSidebar.visibility == .detailOnly }
        #expect(folded)

        model.endTestTake()
        let returned = await waitUntil { model.mainSidebar.visibility == .all }
        #expect(returned)
    }
}
