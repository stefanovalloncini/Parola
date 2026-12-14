import AppKit
import Foundation
import SwiftUI
import Testing
@testable import Parola
import ParolaCore
import ParolaTestSupport

/// A press at `point` held for `seconds`, then let go, each sent to the window the way AppKit hands it on.
@MainActor
private func press(at point: NSPoint, holding seconds: TimeInterval, releasedAt end: NSPoint? = nil, in window: NSWindow) {
    var location = point
    func event(_ type: NSEvent.EventType) -> NSEvent? {
        NSEvent.mouseEvent(
            with: type, location: location, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
        )
    }
    guard let down = event(.leftMouseDown) else { return }
    window.sendEvent(down)
    RunLoop.current.run(until: Date().addingTimeInterval(seconds))
    if let end {
        location = end
        guard let drag = event(.leftMouseDragged) else { return }
        window.sendEvent(drag)
    }
    guard let up = event(.leftMouseUp) else { return }
    window.sendEvent(up)
    RunLoop.current.run(until: Date().addingTimeInterval(0.1))
}

@MainActor
@Suite("Marker labels", .serialized)
struct MarkerLabelsTests {
    private func makeModel(_ label: String, defaults: UserDefaults = temporaryDefaults()) -> AppModel {
        AppModel(skipBootstrap: true, defaults: defaults, libraryURL: makeTempLibraryURL(label))
    }

    private func bundle(_ language: String) throws -> Bundle {
        let path = try #require(Bundle.main.path(forResource: language, ofType: "lproj"))
        return try #require(Bundle(path: path))
    }

    private func capturingTake() -> RecordingSession {
        var take = RecordingSession(
            takeID: 1, source: .microphone, category: .transcription, title: "Take", isStreaming: false, arming: .startingCapture
        )
        take.markCapturing(at: Date())
        return take
    }

    private func actions(of view: some View) -> [String] {
        let probe = view.accessibilityIdentifier("labels.probe")
        let hosted = HostedWindow(probe, width: 300, height: 120)
        defer { hosted.close() }
        return HostedAccessibility.elements(in: hosted.host).first { $0.identifier == "labels.probe" }?.actions ?? []
    }

    private func titles(_ menu: NSMenu) -> [String] {
        menu.update()
        return menu.items.filter { !$0.isSeparatorItem }.map(\.title)
    }

    // MARK: - Settings

    @Test("a first launch stores the default labels in the interface language, and from then on they are the text the user keeps")
    func firstLaunchDefaults() throws {
        let defaults = temporaryDefaults()
        let model = makeModel("marker-labels-defaults", defaults: defaults)
        #expect(model.settings.markerLabels == ["Decision", "Action item", "Question"])
        #expect(defaults.data(forKey: "markerLabels") != nil)
        #expect(MarkerLabels.defaults(bundle: try bundle("it")) == ["Decisione", "Da fare", "Domanda"])

        model.settings.markerLabels = ["Ship it"]
        #expect(makeModel("marker-labels-relaunch", defaults: defaults).settings.markerLabels == ["Ship it"])
    }

    @Test("the list holds six labels of up to 24 characters on one line; it renames, moves and removes, and the menus skip blank ones")
    func editing() {
        let model = makeModel("marker-labels-edit")
        model.settings.markerLabels = []
        for _ in 0..<7 { model.addMarkerLabel() }
        #expect(model.settings.markerLabels.count == 6)
        #expect(!model.canAddMarkerLabel)
        #expect(model.offeredMarkerLabels.isEmpty)

        model.renameMarkerLabel(at: 0, to: "A very long label that runs past the limit")
        #expect(model.settings.markerLabels[0] == "A very long label that r")
        model.renameMarkerLabel(at: 1, to: "Risk\n")
        model.moveMarkerLabel(at: 1, by: -1)
        #expect(Array(model.settings.markerLabels.prefix(2)) == ["Risk ", "A very long label that r"])
        #expect(model.offeredMarkerLabels == ["Risk", "A very long label that r"])
        model.removeMarkerLabel(at: 0)
        #expect(model.offeredMarkerLabels == ["A very long label that r"])
        #expect(model.settings.markerLabels.count == 5)
    }

    @Test("the list goes into a backup and comes back from one, outlives the pane's Reset, and a full reset brings back the defaults")
    func backupAndReset() {
        let previous = DefaultsStore.current
        let defaults = temporaryDefaults("test-marker-labels-")
        DefaultsStore.current = defaults
        defer { DefaultsStore.current = previous }
        let model = makeModel("marker-labels-backup", defaults: defaults)
        model.settings.markerLabels = ["Risk", "Follow up"]

        let payload = SettingsExportService.exportPayload(defaults: defaults)
        #expect(payload["markerLabels"] != nil)
        let restored = temporaryDefaults()
        SettingsExportService.apply(payload, defaults: restored)
        #expect(makeModel("marker-labels-restored", defaults: restored).settings.markerLabels == ["Risk", "Follow up"])

        SettingsResetService.reset(scope: .microphone)
        #expect(makeModel("marker-labels-pane-reset", defaults: defaults).settings.markerLabels == ["Risk", "Follow up"])
        SettingsResetService.resetAll()
        #expect(makeModel("marker-labels-full-reset", defaults: defaults).settings.markerLabels == ["Decision", "Action item", "Question"])
    }

    // MARK: - Menus

    @Test("the menu bar item lists Add Marker and under it each label in order, indented, each giving its label; no labels, no items")
    func menuBarItem() {
        let take = capturingTake()
        let controls = RecordingStatusItem.controls(for: take, markerLabels: ["Decision", "Question"])
        #expect(controls.map(\.title) == ["Stop Recording", "Pause", "Add Marker", "Decision", "Question", "Discard…", "Show Recording"])
        let labelled = RecordingStatusItem.items(controls, target: nil).filter { $0.representedObject != nil }
        #expect(labelled.map(\.title) == ["Decision", "Question"])
        #expect(labelled.map { $0.representedObject as? String } == ["Decision", "Question"])
        #expect(labelled.allSatisfy { $0.indentationLevel == 1 && $0.isEnabled })
        #expect(RecordingStatusItem.menuTitles(for: take) == ["Stop Recording", "Pause", "Add Marker", "Discard…", "Show Recording"])
    }

    @Test("the Recording menu has Add Marker with Label after Add Marker, holding the labels in order; no labels, no submenu")
    func recordingMenu() throws {
        let model = makeModel("marker-labels-menu")
        model.settings.markerLabels = ["Decision", " ", "Question"]
        let menu = NSHostingMenu(rootView: RecordingCommands(model: model))
        menu.update()
        let add = try #require(menu.items.firstIndex { $0.title == "Add Marker" })
        let labelled = menu.items[add + 1]
        #expect(labelled.title == "Add Marker with Label")
        let submenu = try #require(labelled.submenu)
        #expect(titles(submenu) == ["Decision", "Question"])

        model.settings.markerLabels = []
        let plain = NSHostingMenu(rootView: RecordingCommands(model: model))
        plain.update()
        #expect(!plain.items.contains { $0.title == "Add Marker with Label" || $0.hasSubmenu })
        #expect(plain.items.contains { $0.title == "Add Marker" })
    }

    @Test("the marker button's menu puts a plain marker first, then the labels; VoiceOver's actions are its items; no labels, no menu")
    func buttonMenuAndActions() throws {
        var added: [String?] = []
        let groups = TakeMarkerMenu.groups(labels: ["Decision", "Question"], canMark: true) { added.append($0) }
        let menu = NSHostingMenu(rootView: MenuActionGroups(groups: groups))
        let shown = titles(menu)
        #expect(shown == ["Add Marker", "Decision", "Question"])
        let probe = Color.clear.frame(width: 40, height: 20).accessibilityElement().accessibilityLabel(Text(verbatim: "Add Marker"))
        #expect(actions(of: probe.markerLabels(groups, press: MarkerPress())) == shown)

        menu.performActionForItem(at: try #require(menu.items.firstIndex { $0.title == "Question" }))
        menu.performActionForItem(at: try #require(menu.items.firstIndex { $0.title == "Add Marker" }))
        #expect(added == ["Question", nil])

        let none = TakeMarkerMenu.groups(labels: [], canMark: true) { _ in }
        #expect(none.isEmpty)
        #expect(actions(of: probe.markerLabels(none, press: MarkerPress())).isEmpty)
    }

    @Test("a click adds a plain marker; a press held for half a second opens the labels when it lets go, and adds nothing")
    func holdOpensTheLabels() {
        var plain = 0
        var opened: [[String]] = []
        let markerPress = MarkerPress { menu in opened.append(titles(menu)) }
        let groups = TakeMarkerMenu.groups(labels: ["Decision"], canMark: true) { _ in }
        let button = Button { markerPress.release(groups: groups) { plain += 1 } } label: {
            Color.gray.frame(width: 60, height: 40)
        }
        .buttonStyle(.plain)
        .markerLabels(groups, press: markerPress)
        let hosted = HostedWindow(button.frame(width: 200, height: 120), width: 200, height: 120)
        defer { hosted.close() }
        let centre = NSPoint(x: 100, y: 60)

        press(at: centre, holding: 0.05, in: hosted.window)
        #expect(plain == 1)
        #expect(opened.isEmpty)
        press(at: centre, holding: MarkerPress.holdDuration + 0.3, in: hosted.window)
        #expect(plain == 1)
        #expect(opened == [["Add Marker", "Decision"]])
        press(at: centre, holding: 0.05, in: hosted.window)
        #expect(plain == 2, "a click after a hold is a click again")
    }

    @Test("a hold let go off the button leaves it as a fresh one: the next keyboard activation adds a marker, it does not open the labels")
    func holdLetGoElsewhere() async {
        var plain = 0
        var opened: [[String]] = []
        let markerPress = MarkerPress { menu in opened.append(titles(menu)) }
        let groups = TakeMarkerMenu.groups(labels: ["Decision"], canMark: true) { _ in }
        let button = Button { markerPress.release(groups: groups) { plain += 1 } } label: {
            Color.gray.frame(width: 60, height: 40)
        }
        .buttonStyle(.plain)
        .markerLabels(groups, press: markerPress)
        let hosted = HostedWindow(button.frame(width: 200, height: 120), width: 200, height: 120)
        defer { hosted.close() }

        press(at: NSPoint(x: 100, y: 60), holding: MarkerPress.holdDuration + 0.3, releasedAt: NSPoint(x: 180, y: 20), in: hosted.window)
        await Task.yield()
        #expect(plain == 0, "let go off the button, it is no click")
        #expect(opened.isEmpty)

        markerPress.release(groups: groups) { plain += 1 }
        #expect(plain == 1, "Space on the focused button")
        #expect(opened.isEmpty)
    }

    // MARK: - Settings rows

    @Test("each marker label row says which label its field and buttons act on, so three rows do not read alike")
    func rowsNameTheirLabels() {
        let model = makeModel("marker-label-rows")
        model.settings.markerLabels = ["Decision", "Question", " "]
        let hosted = HostedWindow(Form { MarkerLabelRows(pane: "Pane") }.formStyle(.grouped).environment(model), width: 700, height: 600)
        defer { hosted.close() }
        let elements = HostedAccessibility.elements(in: hosted.host)
        func name(_ identifier: String) -> String? { elements.first { $0.identifier?.hasSuffix(identifier) == true }?.name }

        #expect(name("Button.MarkerLabelRemove.0") == "Remove Decision")
        #expect(name("Button.MarkerLabelRemove.2") == "Remove Label 3")
        #expect(name("Button.MarkerLabelUp.1") == "Move Question Up")
        #expect(name("Button.MarkerLabelDown.0") == "Move Decision Down")
        #expect(name("TextField.MarkerLabel.1") == "Label 2")
    }

    // MARK: - Feedback

    @Test("a new marker is said to VoiceOver as Marker, with its label after it when it has one")
    func announced() throws {
        var old = TakeAnnouncer.Moment()
        old.takeID = 1
        old.take = .recording
        var labelled = old
        labelled.markers = 1
        labelled.newestMarkerLabel = "Decision"
        #expect(TakeAnnouncer.lines(from: old, to: labelled).map(\.text) == ["Marker · Decision"])
        var plain = labelled
        plain.markers = 2
        plain.newestMarkerLabel = nil
        #expect(TakeAnnouncer.lines(from: labelled, to: plain).map(\.text) == ["Marker"])
        #expect(TakeAnnouncer.lines(from: plain, to: plain).isEmpty)
        #expect(TakeRemote.markerAdded(label: "Decisione", bundle: try bundle("it")) == "Marcatore · Decisione")
    }

    // MARK: - Recovery

    @Test("a checkpoint written before labels loads with its markers plain; one written with labels brings them back")
    func checkpointLabels() throws {
        let old = #"{"kind":"recording","startedAt":0,"modelName":"m","segments":[],"markers":[4.5]}"#
        let decoded = try JSONDecoder().decode(RecoveryCheckpoint.self, from: Data(old.utf8))
        #expect(decoded.annotations.markers == [4.5])
        #expect(decoded.annotations.markerLabels.isEmpty)

        let annotations = AppModel.TakeAnnotations(markers: [1, 2], markerLabels: [nil, "Decision"])
        let written = RecoveryCheckpoint(kind: .recording, startedAt: Date(timeIntervalSinceReferenceDate: 0), modelName: "m", annotations: annotations)
        let back = try JSONDecoder().decode(RecoveryCheckpoint.self, from: JSONEncoder().encode(written))
        #expect(back.annotations.markerLabels == [nil, "Decision"])
        let plain = RecoveryCheckpoint(kind: .recording, startedAt: Date(), modelName: "m", annotations: AppModel.TakeAnnotations(markers: [1]))
        #expect(plain.markerLabels == nil)
    }
}
