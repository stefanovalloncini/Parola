import AppKit
import AVFoundation
import Foundation
import SwiftUI
import Testing
@testable import Parola
import ParolaCore
import ParolaTestSupport

@MainActor
@Suite("App menus: names and places")
struct AppMenusTests {
    private func makeModel(_ label: String, features: Set<ParolaFeature> = Set(ParolaFeature.allCases)) -> AppModel {
        AppModel(bootstrap: AppBootstrap(
            mode: .test,
            library: makeTempLibraryURL(label),
            defaultsOverride: temporaryDefaults(),
            sideEffects: [],
            filePicker: TestFilePicker(),
            enabledFeaturesOverride: features
        ))
    }

    /// The items AppKit builds from a menu's content, as the menu bar shows them.
    private func items<Content: View>(_ content: Content) -> [NSMenuItem] {
        let menu = NSHostingMenu(rootView: content)
        menu.update()
        return menu.items
    }

    private func titles<Content: View>(_ content: Content) -> [String] {
        items(content).map { $0.isSeparatorItem ? "—" : $0.title }
    }

    @Test("File holds the + menu's ways in, under the + menu's names")
    func fileMenuMatchesTheNewMenu() {
        let model = makeModel("file-menu")
        let newMenu = titles(NewMenuItems().environment(model))
        #expect(newMenu.count == 3, "\(newMenu)")
        let everything = titles(FileCommands(model: model))
        #expect(
            everything == ["New Recording", "New System Audio Recording", "—"] + newMenu
                + ["New Multi-Track Transcript…", "Pause Queue", "New Folder…", "Open Recent", "Save As Parola Document…"]
        )

        let plainModel = makeModel("file-menu-plain", features: [])
        let plainNewMenu = titles(NewMenuItems().environment(plainModel))
        #expect(plainNewMenu.count == 1, "\(plainNewMenu)")
        let plain = titles(FileCommands(model: plainModel))
        #expect(plain == plainNewMenu + ["New Folder…", "Open Recent", "Save As Parola Document…"])
    }

    @Test("View offers as List and as Grid in a group of their own above Sort By, without keys, dimmed until the Library's list is in front")
    func viewMenuOffersTheLibraryLayouts() {
        let menu = items(ListOptionsCommands())
        let titles = menu.map { $0.isSeparatorItem ? "—" : $0.title }
        #expect(titles == ["—", "as List", "as Grid", "—", "Sort By", "Show"], "\(titles)")
        for item in menu.filter({ $0.title.hasPrefix("as ") }) {
            #expect(item.keyEquivalent.isEmpty, "⌘1 and ⌘2 belong to View ▸ Go: \(item.title) \(item.keyEquivalent)")
            #expect(!item.isEnabled, "\(item.title) with no library in front")
        }
    }

    @Test("File and the + menu offer Add to Queue…, and each way in takes the same key in both")
    func fileMenuSharesTheNewMenuKeys() {
        let model = makeModel("file-menu-keys")
        let newMenu = items(NewMenuItems().environment(model))
        #expect(newMenu.map(\.title).last == "Add to Queue…")
        let keyed: (NSMenuItem) -> String = { "\($0.title) \($0.keyEquivalent) \($0.keyEquivalentModifierMask.rawValue)" }
        let newMenuKeys = newMenu.map(keyed)
        let fileKeys = items(FileCommands(model: model)).map(keyed)
        #expect(fileKeys.filter(newMenuKeys.contains) == newMenuKeys, "\(fileKeys) vs \(newMenuKeys)")
    }

    @Test("File's Pause Queue holds a queue with work in it, and reads Resume Queue while the queue is paused")
    func fileMenuPausesTheQueue() throws {
        let model = makeModel("file-menu-pause")
        func toggle() -> (menu: NSMenu, index: Int)? {
            let menu = NSHostingMenu(rootView: FileCommands(model: model))
            menu.update()
            return menu.items.firstIndex { $0.title == "Pause Queue" || $0.title == "Resume Queue" }.map { (menu, $0) }
        }
        let idle = try #require(toggle())
        #expect(idle.menu.items[idle.index].title == "Pause Queue")
        #expect(!idle.menu.items[idle.index].isEnabled, "an empty queue has nothing to pause")

        model.batchJobs = [BatchJob(url: URL(fileURLWithPath: "/tmp/AppMenusTests/a.wav"), status: .transcribing)]
        let running = try #require(toggle())
        #expect(running.menu.items[running.index].isEnabled)
        running.menu.performActionForItem(at: running.index)
        #expect(model.batchQueuePaused)

        let paused = try #require(toggle())
        #expect(paused.menu.items[paused.index].title == "Resume Queue")
        #expect(paused.menu.items[paused.index].isEnabled)
        paused.menu.performActionForItem(at: paused.index)
        #expect(!model.batchQueuePaused)
    }

    @Test("the Transcript menu offers Copy Source Link only for an entry made from a link")
    func transcriptMenuCopiesTheSourceLink() {
        let model = makeModel("transcript-source-link")
        func entry(_ id: String, link: String?) -> LibraryEntry {
            var manifest = ParolaDocument.Manifest(originalAudioName: "\(id).m4a", modelName: "stub", language: "en")
            manifest.sourceLink = link
            return LibraryEntry(id: id, bundleURL: URL(fileURLWithPath: "/tmp/AppMenusTests/\(id).parola"), manifest: manifest)
        }
        model.libraryEntries = [entry("linked", link: "https://example.com/talk"), entry("plain", link: nil)]

        model.selectedEntryID = "linked"
        #expect(titles(TranscriptCommands(model: model)).contains("Copy Source Link"))
        model.selectedEntryID = "plain"
        #expect(!titles(TranscriptCommands(model: model)).contains("Copy Source Link"))
    }

    @Test("Check for Updates… sits under About Parola, off in a build with no update feed")
    func checkForUpdatesInTheAppMenu() throws {
        let appInfo = items(AppInfoCommands(showAbout: {}))
        #expect(appInfo.map(\.title) == ["About Parola", "Check for Updates…"])
        let check = try #require(appInfo.last)
        #expect(check.isEnabled == SparkleUpdater.feedURLConfigured)
    }

    @Test("Captions holds only Live Captions; Auto-Detect Language is a Transcript command, not an Edit one")
    func menusHoldWhatTheirNamesSay() {
        let model = makeModel("menu-places")
        let captions = titles(CaptionsCommands(model: model, liveCaptions: LiveCaptionsController()))
        #expect(!captions.contains("Start Dictation"), "\(captions)")
        #expect(!captions.contains("Show Scratchpad"), "\(captions)")
        #expect(captions.contains("Start Live Captions"), "\(captions)")
        let edit = titles(EditCommands(model: model))
        #expect(!edit.contains("Auto-Detect Language"), "\(edit)")
        let transcript = titles(TranscriptCommands(model: model))
        #expect(transcript.contains("Auto-Detect Language"), "\(transcript)")
    }

    @Test("Captions offers a Listen To picker under Start, with the microphone, system audio and the saved app")
    func captionsListenToPicker() throws {
        let model = makeModel("captions-listen-to")
        model.captionApps = CaptionAppList(observesChanges: false, ownBundleID: nil, runningApps: { [] }, audioBundleIDs: { [] })
        model.settings.liveCaptionsSourceRaw = "app:us.zoom.xos"
        let menu = items(CaptionsCommands(model: model, liveCaptions: LiveCaptionsController()))
        #expect(menu.map(\.title).prefix(2) == ["Start Live Captions", "Listen To"], "\(menu.map(\.title))")
        let picker = try #require(menu.first { $0.title == "Listen To" })
        let rows = try #require(picker.submenu).items
        #expect(rows.filter { !$0.isSeparatorItem }.map(\.title).prefix(2) == ["Microphone", "System Audio"])
        #expect(rows.contains { $0.title == "Zoom (not open)" && $0.state == .on }, "\(rows.map(\.title))")
    }

    @Test("the Playback menu shows Space, ⌘← and ⌘→ on Play, Skip Back and Skip Forward")
    func playbackMenuShowsItsKeys() {
        let playback = items(PlaybackCommands(model: makeModel("playback-keys"))).prefix(3)
        #expect(playback.map(\.title) == ["Play", "Skip Back 5 Seconds", "Skip Forward 5 Seconds"])
        #expect(playback.map(\.keyEquivalent) == [" ", String(UnicodeScalar(NSLeftArrowFunctionKey)!), String(UnicodeScalar(NSRightArrowFunctionKey)!)])
        #expect(playback.map(\.keyEquivalentModifierMask) == [[], [.command], [.command]])
    }

    @Test("a menu key the monitor leaves alone goes straight to its window, so a text field still gets its space")
    func unusedMenuKeySkipsTheMenu() throws {
        let model = makeModel("playback-keys-field")
        model.player = AVPlayer()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 100), styleMask: [.titled], backing: .buffered, defer: true)
        let field = NSTextView(frame: NSRect(x: 0, y: 0, width: 200, height: 100))
        window.contentView = field
        window.makeFirstResponder(field)
        let space = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
            context: nil, characters: " ", charactersIgnoringModifiers: " ", isARepeat: false, keyCode: 49
        ))
        let passedOn = PlaybackKeyMonitor.route(space, window: window, model: model)
        #expect(passedOn == nil)
        #expect(field.string == " ")
        #expect(model.isPlaying == false)

        let letter = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
            context: nil, characters: "a", charactersIgnoringModifiers: "a", isARepeat: false, keyCode: 0
        ))
        let letterPassedOn = PlaybackKeyMonitor.route(letter, window: window, model: model)
        #expect(letterPassedOn === letter)
    }

    @Test("with nothing loaded, ⌘← and Space still go straight to the text view, past the disabled Playback items")
    func menuKeysReachAFieldWithoutAPlayer() throws {
        let model = makeModel("playback-keys-no-player")
        #expect(model.player == nil)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 100), styleMask: [.titled], backing: .buffered, defer: true)
        let field = NSTextView(frame: NSRect(x: 0, y: 0, width: 200, height: 100))
        window.contentView = field
        window.makeFirstResponder(field)
        field.string = "hello"
        field.setSelectedRange(NSRange(location: 5, length: 0))
        let left = String(UnicodeScalar(NSLeftArrowFunctionKey)!)
        let lineStart = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [.command, .function, .numericPad], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, characters: left, charactersIgnoringModifiers: left,
            isARepeat: false, keyCode: 123
        ))
        let lineStartPassedOn = PlaybackKeyMonitor.route(lineStart, window: window, model: model)
        #expect(lineStartPassedOn == nil)
        #expect(field.selectedRange() == NSRange(location: 0, length: 0))

        let space = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
            context: nil, characters: " ", charactersIgnoringModifiers: " ", isARepeat: false, keyCode: 49
        ))
        let spacePassedOn = PlaybackKeyMonitor.route(space, window: window, model: model)
        #expect(spacePassedOn == nil)
        #expect(field.string == " hello")
    }

    @Test("the releases page is the repository's")
    func releasesPage() {
        #expect(SupportLinks.releases.absoluteString == "https://github.com/stefanovalloncini/Parola/releases")
    }
}
