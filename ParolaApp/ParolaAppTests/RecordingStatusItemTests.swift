import AppKit
import Foundation
import SwiftUI
import Testing
@testable import Parola
import ParolaCore
import ParolaTestSupport

private func italianBundle() throws -> Bundle {
    let path = try #require(Bundle.main.path(forResource: "it", ofType: "lproj"))
    return try #require(Bundle(path: path))
}

@MainActor
@Suite("Recording surface settings")
struct RecordingSurfaceSettingsTests {
    private func makeModel(_ defaults: UserDefaults) -> AppModel {
        AppModel(skipBootstrap: true, defaults: defaults, libraryURL: makeTempLibraryURL("surface-settings"))
    }

    @Test("the menu bar item and the pill start on, and each switch is kept and read back")
    func togglesPersist() {
        let defaults = temporaryDefaults()
        let model = makeModel(defaults)
        #expect(model.settings.showRecordingStatusItem)
        #expect(model.settings.showRecordingPill)

        model.settings.showRecordingStatusItem = false
        model.settings.showRecordingPill = false
        #expect(defaults.object(forKey: "showRecordingStatusItem") as? Bool == false)
        #expect(defaults.object(forKey: "showRecordingPill") as? Bool == false)

        defaults.set(true, forKey: "showRecordingPill")
        model.reloadSettings()
        #expect(model.settings.showRecordingStatusItem == false)
        #expect(model.settings.showRecordingPill)
    }

    @Test("the Microphone pane's reset turns both back on, and the bridge may set them")
    func resetAndBridge() {
        for key in ["showRecordingStatusItem", "showRecordingPill"] {
            #expect(SettingsPaneScope.microphone.defaultsKeys.contains(key))
            #expect(ParolaAutomationServer.writableSettingKeys.contains(key))
        }
        let defaults = temporaryDefaults()
        let model = makeModel(defaults)
        model.settings.showRecordingStatusItem = false
        model.settings.showRecordingPill = false

        for key in SettingsPaneScope.microphone.defaultsKeys { defaults.removeObject(forKey: key) }
        model.reloadSettings()

        #expect(model.settings.showRecordingStatusItem)
        #expect(model.settings.showRecordingPill)
    }

    @Test("Settings search finds them from the menu bar or the pill")
    func search() {
        #expect(SettingsSidebarCatalog.matches(route: .microphone, query: "pill"))
        #expect(SettingsSidebarCatalog.matches(route: .microphone, query: "menu bar"))
    }

    @Test("the rows read in Italian")
    func italian() throws {
        let it = try italianBundle()
        #expect(String(localized: "Recording controls", bundle: it) == "Controlli di registrazione")
        #expect(String(localized: "Show the recording in the menu bar", bundle: it) == "Mostra la registrazione nella barra dei menu")
        #expect(
            String(localized: "The time stays in the menu bar while you record, with the recording's controls in its menu.", bundle: it)
                == "Il tempo resta nella barra dei menu mentre registri, con i controlli della registrazione nel suo menu."
        )
        #expect(
            String(localized: "Show a floating recording pill when Parola is in the background", bundle: it)
                == "Mostra una pillola di registrazione fluttuante quando Parola è in background"
        )
        #expect(
            String(localized: "The time and a Stop button float over other apps. Drag the pill wherever you like.", bundle: it)
                == "Il tempo e il pulsante Ferma restano sopra le altre app. Trascina la pillola dove preferisci."
        )
    }
}

private func capturingTake(arming: RecordingSession.Arming = .startingCapture) -> RecordingSession {
    RecordingSession(takeID: 1, source: .microphone, category: .transcription, title: "R", isStreaming: false, arming: arming)
}

@MainActor
private func menuBarTitle(_ take: RecordingSession, at now: Date) -> String {
    RecordingStatusItem.attributedTitle(clock: TakeRemote.clock(for: take, now: now), lamp: TakeRemote.lamp(for: take)).string
}

/// The colour an image draws at its middle, in sRGB.
private func centreColour(of image: NSImage) -> NSColor? {
    guard let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: 32, pixelsHigh: 32, bitsPerSample: 8, samplesPerPixel: 4,
        hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 32
    ), let context = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = context
    image.draw(in: NSRect(x: 0, y: 0, width: 32, height: 32))
    NSGraphicsContext.restoreGraphicsState()
    return rep.colorAt(x: 16, y: 16)?.usingColorSpace(.sRGB)
}

@MainActor
@Suite("Recording status item and pill")
struct RecordingStatusItemTests {
    @Test("the status item's menu offers the take's controls")
    func menu() {
        var take = capturingTake()
        _ = take.markCapturing(at: .now)
        #expect(RecordingStatusItem.menuTitles(for: take)
            == ["Stop Recording", "Pause", "Add Marker", "Discard…", "Show Recording"])
        _ = take.pause(at: .now)
        #expect(RecordingStatusItem.menuTitles(for: take)[1] == "Resume")
    }

    @Test("in the menu itself, Show Parola stands apart from the take's controls")
    @MainActor
    func menuSeparator() {
        var take = capturingTake()
        _ = take.markCapturing(at: .now)
        let menu = RecordingStatusItem.menu(RecordingStatusItem.controls(for: take), target: nil)
        #expect(menu.items.map { $0.isSeparatorItem ? "—" : $0.title }
            == ["Stop Recording", "Pause", "Add Marker", "Discard…", "—", "Show Recording"])
        #expect(!menu.autoenablesItems)
    }

    @Test("Pause, Mark and Discard… wait for a capture; Stop has nothing left once the take finishes")
    func enabledControls() {
        var take = capturingTake(arming: .countIn(remaining: 3))
        #expect(RecordingStatusItem.controls(for: take).map(\.isEnabled) == [true, false, false, false, true])
        _ = take.markCapturing(at: .now)
        #expect(RecordingStatusItem.controls(for: take).map(\.isEnabled) == [true, true, true, true, true])
        _ = take.pause(at: .now)
        #expect(RecordingStatusItem.controls(for: take).map(\.isEnabled) == [true, true, true, true, true])
        _ = take.resume(at: .now)
        _ = take.finish(at: .now)
        #expect(RecordingStatusItem.controls(for: take).map(\.isEnabled) == [false, false, false, false, true])
    }

    @Test("the title is the take's light and its clock: grey and waiting while it starts, red and ticking, a pause sign and held while it pauses")
    func title() {
        let start = Date(timeIntervalSinceReferenceDate: 1_000)
        var take = capturingTake()
        #expect(menuBarTitle(take, at: start) == "\u{FFFC} …")
        #expect(TakeRemote.lamp(for: take) == .waiting)

        _ = take.markCapturing(at: start)
        #expect(menuBarTitle(take, at: start.addingTimeInterval(754)) == "\u{FFFC} 12:34")
        #expect(TakeRemote.lamp(for: take) == .recording)

        _ = take.pause(at: start.addingTimeInterval(754))
        #expect(menuBarTitle(take, at: start.addingTimeInterval(800)) == "\u{FFFC} 12:34")
        #expect(TakeRemote.lamp(for: take) == .paused)

        _ = take.resume(at: start.addingTimeInterval(800))
        #expect(menuBarTitle(take, at: start.addingTimeInterval(3_700)) == "\u{FFFC} 1:00:54")
        _ = take.finish(at: start.addingTimeInterval(3_700))
        #expect(TakeRemote.lamp(for: take) == .waiting)
    }

    @Test("in the menu bar the dot is red and the digits keep their width, in the bar's own colour")
    func attributedTitle() throws {
        let title = RecordingStatusItem.attributedTitle(clock: "12:34", lamp: .recording)
        #expect(title.string == "\u{FFFC} 12:34")
        let dot = try #require((title.attribute(.attachment, at: 0, effectiveRange: nil) as? NSTextAttachment)?.image)
        let red = try #require(centreColour(of: dot))
        #expect(red.redComponent > 0.7)
        #expect(red.greenComponent < 0.3)
        #expect(title.attribute(.foregroundColor, at: 2, effectiveRange: nil) == nil)
        let digits = try #require(title.attribute(.font, at: 2, effectiveRange: nil) as? NSFont)
        #expect(digits.pointSize == NSFont.menuBarFont(ofSize: 0).pointSize)
        #expect(digits.fontDescriptor.object(forKey: .featureSettings) != nil)
    }

    @Test("VoiceOver hears what the take is doing, then its time in words")
    func spoken() {
        let english = Locale(identifier: "en_US")
        let start = Date(timeIntervalSinceReferenceDate: 1_000)
        var take = capturingTake()
        #expect(TakeRemote.spokenStatus(for: take, at: start, locale: english) == "Getting ready to record")
        _ = take.markCapturing(at: start)
        let at = start.addingTimeInterval(754)
        #expect(TakeRemote.spokenStatus(for: take, at: at, locale: english) == "Recording, 12 minutes, 34 seconds")
        _ = take.pause(at: at)
        #expect(TakeRemote.spokenStatus(for: take, at: at, locale: english) == "Paused, 12 minutes, 34 seconds")
        _ = take.resume(at: at)
        _ = take.finish(at: at)
        #expect(TakeRemote.spokenStatus(for: take, at: at, locale: english) == "Finishing, 12 minutes, 34 seconds")
    }

    @Test("the pill shows only in the background, during a take, when it's on")
    func pill() {
        #expect(RecordingPill.shouldShow(appActive: false, takeRunning: true, enabled: true))
        #expect(!RecordingPill.shouldShow(appActive: true, takeRunning: true, enabled: true))
        #expect(!RecordingPill.shouldShow(appActive: false, takeRunning: false, enabled: true))
        #expect(!RecordingPill.shouldShow(appActive: false, takeRunning: true, enabled: false))
    }

    @Test("the pill's × puts it away for the take, but a failure it holds, or a call that ended, still shows")
    func pillHiddenForTake() {
        #expect(!RecordingPill.shouldShow(appActive: false, takeRunning: true, enabled: true, hiddenForTake: true))
        #expect(RecordingPill.shouldShow(appActive: false, takeRunning: false, enabled: true, failureHeld: true, hiddenForTake: true))
        #expect(RecordingPill.shouldShow(appActive: false, takeRunning: true, enabled: true, hiddenForTake: true, callEnded: true))
        #expect(!RecordingPill.shouldShow(appActive: true, takeRunning: true, enabled: true, hiddenForTake: true, callEnded: true))
        #expect(!RecordingPill.shouldShow(appActive: false, takeRunning: false, enabled: false, failureHeld: true, hiddenForTake: true))
    }

    @Test("while the pill is put away the menu offers it back, ahead of Show Recording")
    @MainActor
    func showPillInTheMenu() {
        var take = capturingTake()
        _ = take.markCapturing(at: .now)
        let controls = RecordingStatusItem.controls(for: take, liveTranscriptShown: false, pillHidden: true)
        #expect(controls.map(\.title)
            == ["Stop Recording", "Pause", "Add Marker", "Discard…", "Show Live Transcript", "Show Recording Pill", "Show Recording"])
        let menu = RecordingStatusItem.menu(controls, target: nil)
        #expect(menu.items.suffix(3).map { $0.isSeparatorItem ? "—" : $0.title } == ["Show Recording Pill", "—", "Show Recording"])
    }

    @Test("the pill sits where it was left, or bottom centre of the main screen, above the dictation overlay, when that spot is gone")
    func placement() {
        let size = NSSize(width: 160, height: 42)
        let screen = NSRect(x: 0, y: 0, width: 1440, height: 875)
        let kept = RecordingPill.frame(size: size, remembered: NSPoint(x: 1200, y: 700), screens: [screen], fallback: screen)
        #expect(kept == NSRect(x: 1200, y: 700, width: 160, height: 42))
        let offScreen = RecordingPill.frame(size: size, remembered: NSPoint(x: 1400, y: 700), screens: [screen], fallback: screen)
        #expect(offScreen.origin == NSPoint(x: 640, y: 268))
        let fresh = RecordingPill.frame(size: size, remembered: nil, screens: [screen], fallback: screen)
        #expect(fresh == NSRect(x: 640, y: 268, width: 160, height: 42))
        for hasPartial in [false, true] {
            let overlay = DictationHUDPlacement.frame(DictationHUDPlacement.Context(
                style: .overlay, hasPartial: hasPartial, failedMessageVisible: false, listeningCompact: true,
                anchor: nil, screenFrame: screen, screenVisibleFrame: screen
            ))
            #expect(!fresh.intersects(overlay), "the dictation overlay covers the pill, words \(hasPartial)")
        }
        let second = NSRect(x: 1440, y: 0, width: 1920, height: 1055)
        let onTheOther = RecordingPill.frame(size: size, remembered: NSPoint(x: 3000, y: 50), screens: [screen, second], fallback: screen)
        #expect(onTheOther.origin == NSPoint(x: 3000, y: 50))
    }

    @Test("the strings read in Italian")
    func italian() throws {
        let it = try italianBundle()
        let italian = Locale(identifier: "it_IT")
        #expect(RecordingStatusItem.showParolaControl(bundle: it).title == "Mostra registrazione")
        var running = capturingTake()
        _ = running.markCapturing(at: .now)
        #expect(RecordingStatusItem.controls(for: running, pillHidden: true, bundle: it).map(\.title).contains("Mostra la pillola di registrazione"))
        let start = Date(timeIntervalSinceReferenceDate: 1_000)
        var take = capturingTake()
        #expect(TakeRemote.spokenStatus(for: take, at: start, bundle: it, locale: italian) == "Preparazione della registrazione")
        _ = take.markCapturing(at: start)
        let at = start.addingTimeInterval(754)
        let time = AppFormat.spokenDuration(seconds: 754, locale: italian)
        #expect(TakeRemote.spokenStatus(for: take, at: at, bundle: it, locale: italian) == "Registrazione, \(time)")
        _ = take.pause(at: at)
        #expect(TakeRemote.spokenStatus(for: take, at: at, bundle: it, locale: italian) == "In pausa, \(time)")
        _ = take.resume(at: at)
        _ = take.finish(at: at)
        #expect(TakeRemote.spokenStatus(for: take, at: at, bundle: it, locale: italian) == "Chiusura in corso, \(time)")
    }
}

@MainActor
@Suite("Paused and starting read without colour")
struct TakeStateWithoutColourTests {
    @Test("a starting take shows what it waits on, never a 0:00 that reads as recording")
    func armingClock() {
        let now = Date(timeIntervalSinceReferenceDate: 1_000)
        #expect(TakeRemote.clock(for: capturingTake(arming: .countIn(remaining: 3)), now: now) == "…")
        #expect(TakeRemote.clock(for: capturingTake(arming: .startingCapture), now: now) == "…")
        #expect(TakeRemote.clock(for: capturingTake(arming: .preparingModel(name: "openai_whisper-tiny", download: nil)), now: now) == "…")
        let downloading = TakeRemote.clock(
            for: capturingTake(arming: .preparingModel(name: "openai_whisper-tiny", download: 0.42)), now: now
        )
        #expect(downloading == AppFormat.percent(0.42))
        var take = capturingTake()
        _ = take.markCapturing(at: now)
        #expect(TakeRemote.clock(for: take, now: now.addingTimeInterval(75)) == "1:15")
    }

    @Test("a paused take draws a pause sign in the dot's place, on the pill, the sidebar row and in the menu bar")
    func pausedSign() throws {
        var take = capturingTake()
        _ = take.markCapturing(at: .now)
        #expect(TakeLight.symbol(for: take) == nil)
        _ = take.pause(at: .now)
        #expect(TakeLight.symbol(for: take) == "pause.fill")
        let title = RecordingStatusItem.attributedTitle(clock: "12:34", lamp: .paused)
        let attachment = try #require(title.attribute(.attachment, at: 0, effectiveRange: nil) as? NSTextAttachment)
        #expect(attachment.image != nil)
        let recording = RecordingStatusItem.attributedTitle(clock: "12:34", lamp: .recording)
        #expect(recording.string == "\u{FFFC} 12:34", "the dot is a symbol too, so the item keeps its width as the state changes")
    }
}

@MainActor
@Suite("Recording surfaces follow the take", .serialized)
struct RecordingSurfaceTests {
    @Test("the status item comes with the take, follows its pause and its setting, and goes with it")
    func statusItemFollowsTheTake() async throws {
        let audio = try tempWAV("status-item")
        defer { try? FileManager.default.removeItem(at: audio) }
        let model = makeRecordingModel("status-item")
        let item = RecordingStatusItem(statusBar: nil)
        item.bind(model)
        #expect(item.face == nil)

        model.installTestTake(source: .microphone, liveSource: StubSource(url: audio), startedAt: Date(timeIntervalSinceNow: -754))
        let shown = await waitUntil { item.face?.clock.hasPrefix("12:3") == true }
        #expect(shown)
        #expect(item.face?.lamp == .recording)
        #expect(item.face?.controls.map(\.title) == ["Stop Recording", "Pause", "Add Marker", "Decision", "Action item", "Question", "Mute Microphone", "Microphone", "Discard…", "Show Recording"])

        #expect(model.pauseTake())
        let paused = await waitUntil { item.face?.lamp == .paused }
        #expect(paused)
        #expect(item.face?.controls[1].title == "Resume")
        #expect(model.resumeTake())
        let resumed = await waitUntil { item.face?.lamp == .recording }
        #expect(resumed)

        model.settings.showRecordingStatusItem = false
        let hidden = await waitUntil { item.face == nil }
        #expect(hidden)
        model.settings.showRecordingStatusItem = true
        let back = await waitUntil { item.face != nil }
        #expect(back)

        model.endTestTake()
        let gone = await waitUntil { item.face == nil }
        #expect(gone)
    }

    @Test("with the menu bar extra shown the take goes to the extra and leads its menu; with it hidden the item keeps the take")
    func takeLivesInTheExtraWhenItIsShown() async throws {
        let audio = try tempWAV("status-extra")
        defer { try? FileManager.default.removeItem(at: audio) }
        let model = makeRecordingModel("status-extra")
        let extra = FakeTakeHost()
        let item = RecordingStatusItem(statusBar: nil)
        item.extra = extra
        item.bind(model)

        model.showMenuBarExtra = true
        model.installTestTake(source: .microphone, liveSource: StubSource(url: audio), startedAt: Date(timeIntervalSinceNow: -30))
        let handed = await waitUntil { extra.faces.last?.lamp == .recording }
        #expect(handed)
        #expect(extra.items.last?.map(\.title) == ["Stop Recording", "Pause", "Add Marker", "Decision", "Action item", "Question", "Mute Microphone", "Microphone", "Discard…", "", "Show Recording"])

        model.showMenuBarExtra = false
        let taken = await waitUntil { extra.clears > 0 }
        #expect(taken, "the extra lets go of the take once it is hidden")
        #expect(item.face?.lamp == .recording)

        model.endTestTake()
        let gone = await waitUntil { item.face == nil }
        #expect(gone)
    }

    @Test("the pill shows while Parola is in the background with a take running, and only then")
    func pillFollowsTheTakeAndActivation() async throws {
        let audio = try tempWAV("pill")
        defer { try? FileManager.default.removeItem(at: audio) }
        let model = makeRecordingModel("pill")
        let pill = RecordingPill(makesPanel: false)
        pill.bind(model, appActive: true)

        model.installTestTake(source: .microphone, liveSource: StubSource(url: audio))
        await settle()
        #expect(!pill.isShown)
        pill.appActiveChanged(false)
        #expect(pill.isShown)

        model.settings.showRecordingPill = false
        let off = await waitUntil { !pill.isShown }
        #expect(off)
        model.settings.showRecordingPill = true
        let on = await waitUntil { pill.isShown }
        #expect(on)

        pill.appActiveChanged(true)
        #expect(!pill.isShown)
        pill.appActiveChanged(false)
        #expect(pill.isShown)

        model.endTestTake()
        let gone = await waitUntil { !pill.isShown }
        #expect(gone)
    }

    @Test("the pill's × puts it away while the take records on; the menu bar item brings it back, and so does the next take")
    func pillHiddenUntilTheNextTake() async throws {
        let audio = try tempWAV("pill-hidden")
        defer { try? FileManager.default.removeItem(at: audio) }
        let model = makeRecordingModel("pill-hidden")
        let pill = RecordingPill(makesPanel: false, appIsActive: { false })
        pill.bind(model, appActive: false)
        let item = RecordingStatusItem(statusBar: nil, appIsActive: { false })
        item.bind(model)
        @MainActor func offersPill() -> Bool { item.face?.controls.contains { $0.title == "Show Recording Pill" } == true }

        model.installTestTake(source: .microphone, liveSource: StubSource(url: audio))
        let shown = await waitUntil { pill.isShown && item.face != nil }
        #expect(shown)
        #expect(!offersPill())

        model.hideRecordingPillForTake()
        let hidden = await waitUntil { !pill.isShown && offersPill() }
        #expect(hidden)
        #expect(model.takeIsRunning)

        model.showRecordingPillAgain()
        let back = await waitUntil { pill.isShown && !offersPill() }
        #expect(back)

        model.hideRecordingPillForTake()
        let hiddenAgain = await waitUntil { !pill.isShown }
        #expect(hiddenAgain)
        model.endTestTake()
        model.installTestTake(source: .microphone, liveSource: StubSource(url: audio))
        defer { model.endTestTake() }
        let nextTake = await waitUntil { pill.isShown && item.face != nil }
        #expect(nextTake)
        #expect(!offersPill())
    }

    @Test("VoiceOver can put the pill away from its clock, as the × does on hover")
    func hideFromVoiceOver() async throws {
        let audio = try tempWAV("pill-hide-ax")
        defer { try? FileManager.default.removeItem(at: audio) }
        let model = makeRecordingModel("pill-hide-ax")
        model.installTestTake(source: .microphone, liveSource: StubSource(url: audio), startedAt: Date(timeIntervalSinceNow: -30))
        defer { model.endTestTake() }
        var hidden = 0
        let face = RecordingPillFace(model: model, isOnScreen: true, onShowParola: {}, onStop: { _ in }, onHide: { hidden += 1 }, onSize: { _ in })
        let hosted = HostedWindow(face.environment(model), width: 400, height: 80)
        defer { hosted.close() }
        @MainActor func clock() -> HostedAccessibility.Element? {
            HostedAccessibility.elements(in: hosted.host).first { $0.identifier?.hasSuffix("RecordingPill.Button.ShowParola") == true }
        }
        let drawn = await waitUntil { clock()?.actions.contains("Hide Recording Pill") == true }
        #expect(drawn, "the clock offers \(clock()?.actions ?? [])")
        let element = try #require(clock())
        #expect(HostedAccessibility.perform("Hide Recording Pill", on: element))
        #expect(hidden == 1)
    }

    @Test("the pointer over the panel, as another app's mouse moves tell it, reveals the × and Pause where hover is silent")
    func pointerRevealsControls() async throws {
        let audio = try tempWAV("pill-pointer")
        defer { try? FileManager.default.removeItem(at: audio) }
        let model = makeRecordingModel("pill-pointer")
        model.installTestTake(source: .microphone, liveSource: StubSource(url: audio), startedAt: Date(timeIntervalSinceNow: -30))
        defer { model.endTestTake() }
        let pointer = PillPointer()
        let hosted = HostedWindow(PointerFace(model: model, pointer: pointer).environment(model), width: 400, height: 80)
        defer { hosted.close() }
        @MainActor func shows(_ suffix: String) -> Bool {
            HostedAccessibility.elements(in: hosted.host).contains { $0.identifier?.hasSuffix(suffix) == true }
        }
        let drawn = await waitUntil { shows("RecordingPill.Button.Stop") }
        #expect(drawn)
        #expect(!shows("RecordingPill.Button.HidePill"))

        pointer.inside = true
        let revealed = await waitUntil { shows("RecordingPill.Button.HidePill") && shows("RecordingPill.Button.Pause") }
        #expect(revealed)
    }

    @Test("the pill's empty glass is drawn, faintly, so a press there stays on the pill")
    func glassCatchesPresses() async throws {
        let audio = try tempWAV("pill-floor")
        defer { try? FileManager.default.removeItem(at: audio) }
        let model = makeRecordingModel("pill-floor")
        model.installTestTake(source: .microphone, liveSource: StubSource(url: audio), startedAt: Date(timeIntervalSinceNow: -30))
        defer { model.endTestTake() }
        let renderer = ImageRenderer(content: RecordingPillFace(model: model, isOnScreen: false, onShowParola: {}, onStop: { _ in }, onSize: { _ in }).environment(model))
        renderer.scale = 2
        let image = try #require(renderer.cgImage)
        let bitmap = NSBitmapImageRep(cgImage: image)
        let inset = RecordingPillFace.hideOverhang
        let gap = try #require(bitmap.colorAt(x: Int((inset + 8) * 2), y: Int((inset + DS.Floating.capsuleHeight / 2) * 2)))
        #expect(gap.alphaComponent > 0, "between the capsule's end and its light")
        let margin = try #require(bitmap.colorAt(x: 0, y: 0))
        #expect(margin.alphaComponent == 0, "the room left for the × stays clear")
    }

    @Test("Show Parola puts the Stage up before the window comes forward")
    func showParola() throws {
        let audio = try tempWAV("show-parola")
        defer { try? FileManager.default.removeItem(at: audio) }
        let model = makeRecordingModel("show-parola")
        model.installTestTake(source: .microphone, liveSource: StubSource(url: audio))
        model.route = .transcript

        var routeWhenForward: AppModel.Route?
        TakeRemote.showParola(model) { routeWhenForward = model.route }

        #expect(routeWhenForward == .recording)
        #expect(model.route == .recording)
        model.endTestTake()
    }

    @Test("Stop during a count-in ends it as its own Cancel does")
    func stopEndsACountIn() {
        let model = makeRecordingModel("remote-stop-count-in")
        model.settings.recordingCountInSeconds = 3
        model.startRecording(source: .microphone)
        // A Stop that fails to end the count-in would otherwise reach the microphone three seconds on.
        defer { model.cancelRecordingCountdown() }
        #expect(model.recordingCountdown != nil)

        TakeRemote.stop(model)

        #expect(model.recordingCountdown == nil)
        #expect(model.recording == nil)
    }

    @Test("Discard… asks first, and a refused question keeps the take")
    func discardAsksFirst() async throws {
        let audio = try tempWAV("remote-discard")
        defer { try? FileManager.default.removeItem(at: audio) }
        let model = makeRecordingModel("remote-discard")
        model.installTestTake(source: .microphone, liveSource: StubSource(url: audio))

        var asked = 0
        let kept = await TakeRemote.discard(model) { asked += 1; return false }

        #expect(asked == 1)
        #expect(!kept)
        #expect(model.recording?.state == .recording)
        model.endTestTake()
    }

    @Test("a Discard answered after the take ended deletes nothing")
    func discardAnsweredLate() async throws {
        let audio = try tempWAV("remote-discard-late")
        defer { try? FileManager.default.removeItem(at: audio) }
        let model = makeRecordingModel("remote-discard-late")
        model.installTestTake(source: .microphone, liveSource: StubSource(url: audio))

        let discarded = await TakeRemote.discard(model) {
            model.endTestTake()
            return true
        }

        #expect(!discarded)
        #expect(model.recording == nil)
        #expect(FileManager.default.fileExists(atPath: audio.path))
        let saved = await model.library.list()
        #expect(saved.isEmpty)
    }

    @Test("one Discard question at a time: a second Discard… while it stands does nothing")
    func discardAsksOnce() async throws {
        let audio = try tempWAV("remote-discard-once")
        defer { try? FileManager.default.removeItem(at: audio) }
        let model = makeRecordingModel("remote-discard-once")
        model.installTestTake(source: .microphone, liveSource: StubSource(url: audio))

        var asked = 0
        var second: Bool?
        var askingMeanwhile: Bool?
        let first = await TakeRemote.discard(model) {
            asked += 1
            askingMeanwhile = TakeRemote.askingToDiscard
            second = await TakeRemote.discard(model) { asked += 1; return true }
            return false
        }

        #expect(asked == 1)
        #expect(askingMeanwhile == true)
        #expect(second == false)
        #expect(!first)
        #expect(!TakeRemote.askingToDiscard)
        #expect(model.recording?.state == .recording)
        model.endTestTake()
    }

    @Test("a count-in runs only with Parola in front; in the background the take starts at once")
    func countInNeedsParolaInFront() throws {
        let audio = try tempWAV("count-in-front")
        defer { try? FileManager.default.removeItem(at: audio) }
        let model = makeRecordingModel("count-in-front")
        model.settings.useStreaming = false
        model.takeCaptureOverride = { _ in StubSource(url: audio) }
        model.settings.recordingCountInSeconds = 3
        defer { model.cancelCurrentWork() }

        model.startRecording(source: .microphone)
        #expect(model.recordingCountdown == 3)
        model.cancelRecordingCountdown()
        #expect(model.recording == nil)

        model.appIsActive = { false }
        model.startRecording(source: .microphone)
        #expect(model.recordingCountdown == nil)
        #expect(model.recording?.state == .arming(.startingCapture))
    }

    @Test("the status item starts ticking once a real take reaches recording, not while it arms")
    func tickStartsWhenArmingBecomesRecording() async throws {
        let audio = try tempWAV("tick-arming")
        defer { try? FileManager.default.removeItem(at: audio) }
        let model = makeRecordingModel("tick-arming")
        model.settings.useStreaming = false
        await model.pinModel("openai_whisper-tiny")
        model.takeCaptureOverride = { _ in StubSource(url: audio) }
        defer { await model.discardTake() }
        let item = RecordingStatusItem(statusBar: nil)
        item.bind(model)
        #expect(item.face == nil)

        model.startRecording(source: .microphone)
        #expect(model.recording?.state == .arming(.startingCapture))
        let shown = await waitUntil { item.face != nil }
        #expect(shown)
        #expect(item.face?.clock == "…", "a take still starting has no time to show")

        let recording = await waitUntil { model.recording?.state == .recording }
        #expect(recording)
        let first = item.face?.clock
        let ticking = await waitUntil { item.face?.clock != first }
        #expect(ticking, "the item still reads \(first ?? "nothing") a second into the take")
    }
}

// Closures inside #expect/#require arguments can share a symbol with a later closure in the same test (Swift 6.4); bind waits first.
extension TranscriberMockSuites {
    @MainActor
    @Suite("Recording surfaces stop the take", .serialized)
    struct RecordingSurfaceStopTests {
        @Test("Stop from the menu bar or the pill stops a running take and lets it land")
        func stopLandsTheTake() async throws {
            let audio = try makeTakeWAV("remote-stop", seconds: 1)
            defer { try? FileManager.default.removeItem(at: audio) }
            try await withMocksCleared(.transcriber) {
                await installMockTranscriber(segments: [(0, 1, "stopped from afar")])
                let model = makeRecordingModel("remote-stop")
                model.installTestTake(source: .microphone, liveSource: StubSource(url: audio), startedAt: Date(timeIntervalSinceNow: -1))

                TakeRemote.stop(model)

                let stopping = model.recording?.isCapturing == false
                #expect(stopping)
                let landed = await landedEntry(model, timeoutMs: 30_000)
                #expect(landed != nil)
            }
        }
    }
}

@Suite("Recording surfaces wiring")
struct RecordingSurfaceWiringTests {
    private func source(_ name: String) throws -> String {
        let path = #filePath.replacingOccurrences(
            of: "ParolaAppTests/RecordingStatusItemTests.swift",
            with: "ParolaApp/\(name).swift"
        )
        return try String(contentsOfFile: path, encoding: .utf8).split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    @Test("the app delegate binds both surfaces and tells the pill when Parola goes to the background and comes back")
    func delegateWiring() throws {
        let delegate = try source("AppDelegate")
        #expect(delegate.contains("recordingStatusItem.bind(model)"))
        #expect(delegate.contains("recordingPill.bind(model, appActive: NSApp.isActive)"))
        #expect(delegate.contains("recordingPill.appActiveChanged(false)"))
        #expect(delegate.contains("recordingPill.appActiveChanged(true)"))
        #expect(delegate.contains("recordingStatusItem.appBecameActive()"))
        #expect(delegate.contains("dockBadge.appBecameActive()"))
    }

    @Test("the menu bar's record actions leave Parola where it is")
    func menuBarRecordActions() throws {
        let menuBar = try source("MenuBarController")
        #expect(menuBar.contains("@objc private func recordMic() { model?.startRecording(source: .microphone) }"))
        #expect(menuBar.contains("@objc private func recordSystem() { model?.startRecording(source: .systemAudio) }"))
        #expect(!menuBar.contains("openParola() model?.start"))
    }

    @Test("the Microphone pane shows both switches wherever a take can be recorded")
    func paneRows() throws {
        let pane = try source("Views/Settings/MicrophonePane")
        #expect(pane.contains("if RecordControl.primarySource(features: model.features) != nil { RecordingControlsSection(pane: \"Microphone\") }"))
        #expect(pane.contains("SettingsSection(\"Recording controls\") {"))
        #expect(pane.contains("Toggle(\"\", isOn: $settings.showRecordingStatusItem)"))
        #expect(pane.contains("Toggle(\"\", isOn: $settings.showRecordingPill)"))
    }
}

@MainActor
@Suite("Recording controls in a meetings-only build", .serialized)
struct RecordingControlsMeetingsOnlyTests {
    @Test("Record Meetings carries the switches only when the build has no Microphone pane")
    func whereTheSwitchesGo() {
        #expect(RecordMeetingsPane.showsRecordingControls(features: FeatureSet(enabled: [.meetings])))
        #expect(!RecordMeetingsPane.showsRecordingControls(features: .all))
        #expect(!RecordMeetingsPane.showsRecordingControls(features: FeatureSet(enabled: [.meetings, .micRecording])))
        #expect(!RecordMeetingsPane.showsRecordingControls(features: FeatureSet(enabled: [.meetings, .dictation])))
        let meetingsOnly = FeatureSet(enabled: [.meetings])
        for key in ["showRecordingStatusItem", "showRecordingPill"] {
            #expect(SettingsPaneScope.recordMeetings.defaultsKeys(features: meetingsOnly).contains(key), "the pane's reset covers what it shows")
            #expect(!SettingsPaneScope.recordMeetings.defaultsKeys(features: .all).contains(key), "and only where it shows them")
            #expect(SettingsPaneScope.microphone.defaultsKeys(features: .all).contains(key))
        }
    }

    @Test("Record Meetings' Reset to Defaults clears the switches only in a build where the pane shows them")
    func resetFollowsTheBuild() {
        let previous = DefaultsStore.current
        let defaults = temporaryDefaults("test-meetings-reset-")
        DefaultsStore.current = defaults
        defer { DefaultsStore.current = previous }
        for key in ["showRecordingStatusItem", "showRecordingPill"] { defaults.set(false, forKey: key) }

        SettingsResetService.reset(scope: .recordMeetings, features: .all)
        #expect(defaults.object(forKey: "showRecordingStatusItem") != nil, "a full build's Record Meetings doesn't show the switch")
        #expect(defaults.object(forKey: "showRecordingPill") != nil)

        SettingsResetService.reset(scope: .recordMeetings, features: FeatureSet(enabled: [.meetings]))
        #expect(defaults.object(forKey: "showRecordingStatusItem") == nil)
        #expect(defaults.object(forKey: "showRecordingPill") == nil)
    }

    @Test("searching for the pill or the menu bar, in English or Italian, finds the pane that shows the switches in this build")
    func searchFollowsTheBuild() {
        func found(_ query: String, _ features: FeatureSet) -> [SettingsRoute] {
            SettingsSidebarCatalog.visibleGroups(features: features, search: query).flatMap(\.routes)
        }
        let meetingsOnly = FeatureSet(enabled: [.meetings])
        for query in ["pill", "menu bar", "pillola", "barra dei menu"] {
            #expect(found(query, meetingsOnly).contains(.recordMeetings), "\(query) in a meetings-only build")
            #expect(found(query, .all).contains(.microphone), "\(query) in a full build")
            #expect(!found(query, .all).contains(.recordMeetings), "\(query) leads a full build to Microphone only")
        }
    }

    @Test("a meetings-only build's Record Meetings pane shows both switches; a full build's leaves them to Microphone")
    func hostedPane() async {
        func identifiers(_ features: Set<ParolaFeature>) async -> [String] {
            let model = AppModel(
                skipBootstrap: true, defaults: temporaryDefaults(), libraryURL: makeTempLibraryURL("meetings-only-pane"), features: features
            )
            let hosted = HostedWindow(RecordMeetingsPane().environment(model), width: 700, height: 1_400)
            defer { hosted.close() }
            await waitUntil { !HostedAccessibility.elements(in: hosted.host).isEmpty }
            return HostedAccessibility.elements(in: hosted.host).compactMap(\.identifier)
        }
        let meetingsOnly = await identifiers([.meetings])
        #expect(meetingsOnly.contains { $0.hasSuffix("RecordMeetings.Toggle.ShowRecordingStatusItem") })
        #expect(meetingsOnly.contains { $0.hasSuffix("RecordMeetings.Toggle.ShowRecordingPill") })
        let full = await identifiers(Set(ParolaFeature.allCases))
        #expect(!full.contains { $0.hasSuffix("RecordMeetings.Toggle.ShowRecordingPill") })
        #expect(full.contains { $0.hasSuffix("RecordMeetings.Toggle.AppOnly") }, "the pane itself drew")
    }
}


@MainActor
private final class FakeTakeHost: TakeMenuHost {
    private(set) var faces: [RecordingStatusItem.Face] = []
    private(set) var items: [[NSMenuItem]] = []
    private(set) var clears = 0
    var hasTake: Bool { !faces.isEmpty && clears == 0 }

    func showTake(face: RecordingStatusItem.Face, items: [NSMenuItem]) {
        faces.append(face)
        self.items.append(items)
        clears = 0
    }

    func clearTake() {
        guard hasTake else { return }
        clears += 1
    }
}

/// The pill's face fed by a pointer signal, as `RecordingPillView` feeds it.
private struct PointerFace: View {
    let model: AppModel
    let pointer: PillPointer

    var body: some View {
        RecordingPillFace(model: model, isOnScreen: true, onShowParola: {}, onStop: { _ in }, onSize: { _ in }, pointerInside: pointer.inside)
    }
}
