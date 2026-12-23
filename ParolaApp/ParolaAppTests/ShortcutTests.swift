import Foundation
import Testing
@testable import Parola
import ParolaCore
import ParolaTestSupport

@MainActor
@Suite("Shortcut buttons")
struct ShortcutButtonsTests {
    private func store(
        installed: Set<String> = [], features: FeatureSet = .all, defaults: UserDefaults = temporaryDefaults()
    ) async -> ShortcutStore {
        let store = ShortcutStore(defaults: defaults, features: features, isInstalled: { installed.contains($0) })
        await store.refreshMeetingApps()
        return store
    }

    @Test("the defaults lead with the first meeting app that is installed")
    func defaultsWithAMeetingApp() async {
        let shortcuts = await store(installed: ["com.google.Meet", "com.microsoft.teams"])
        #expect(shortcuts.items.map(\.id) == ["app.com.microsoft.teams", "liveCaptions", "openFiles", "link"])
        #expect(shortcuts.items.first?.appName == "Microsoft Teams")
    }

    @Test("with no meeting app installed the first default records system audio")
    func defaultsWithoutAMeetingApp() async {
        let shortcuts = await store()
        #expect(shortcuts.items.map(\.id) == ["systemAudio", "liveCaptions", "openFiles", "link"])
    }

    @Test("a shortcut whose feature is off in this build is left out")
    func featureGating() async {
        let features = FeatureSet(enabled: [.liveCaptions, .micRecording])
        let shortcuts = await store(installed: ["us.zoom.xos"], features: features)
        shortcuts.add(.of(.microphone))
        shortcuts.add(.of(.batch))
        #expect(shortcuts.items.map(\.id) == ["liveCaptions", "openFiles", "microphone"])
        #expect(shortcuts.all.map(\.id).contains("app.us.zoom.xos"), "the saved list keeps what the build hides")
    }

    @Test("the list survives a relaunch, in order, and Reset brings the defaults back")
    func roundTripAndReset() async {
        let defaults = temporaryDefaults()
        let first = await store(installed: ["us.zoom.xos"], defaults: defaults)
        first.add(.of(.scratchpad))
        first.remove(.of(.link))
        first.move(.of(.scratchpad), by: -1)
        let before = first.items.map(\.id)

        let second = await store(installed: ["us.zoom.xos"], defaults: defaults)
        #expect(second.items.map(\.id) == before)

        for key in SettingsPaneScope.shortcuts.resetKeys(features: .all) { defaults.removeObject(forKey: key) }
        second.reload()
        #expect(second.items.map(\.id) == ["app.us.zoom.xos", "liveCaptions", "openFiles", "link"])
    }

    @Test("the shortcuts keys are in the pane's reset scope and the settings export")
    func resetAndExportScope() {
        let keys = SettingsPaneScope.shortcuts.resetKeys(features: .all)
        #expect(keys.contains(ShortcutStore.listKey) && keys.contains(ShortcutStore.sidebarKey) && keys.contains(ShortcutStore.libraryPageKey))
        let defaults = temporaryDefaults()
        defaults.set("[]", forKey: ShortcutStore.listKey)
        #expect(SettingsExportService.exportPayload(defaults: defaults)[ShortcutStore.listKey] as? String == "[]")
    }

    @Test("an app hidden from Record an App leaves its lists, stays hidden after a relaunch, and comes back when shown or on Reset")
    func hiddenRecordApps() async {
        let defaults = temporaryDefaults()
        let first = await store(defaults: defaults)
        let playing = [
            CaptionAppList.App(bundleID: "com.apple.Music", name: "Music", isMeetingApp: false),
            CaptionAppList.App(bundleID: "us.zoom.xos", name: "Zoom", isMeetingApp: true),
        ]
        let meeting = [LibraryShortcut.app(bundleID: "us.zoom.xos", name: "Zoom"), .app(bundleID: "com.microsoft.teams", name: "Microsoft Teams")]
        let name: (String) -> String = { "Name of \($0)" }

        first.setHidden(true, bundleID: "com.apple.Music")
        first.setHidden(true, bundleID: "com.microsoft.teams")
        first.setHidden(true, bundleID: "com.closed.App")
        let lists = ShortcutAddMenuItems.recordAppLists(playing: playing, meeting: meeting, store: first, name: name)
        #expect(lists.playing.map(\.bundleID) == ["us.zoom.xos"])
        #expect(lists.meeting.isEmpty)
        #expect(lists.hideable.map(\.bundleID) == ["com.apple.Music", "us.zoom.xos", "com.microsoft.teams", "com.closed.App"])
        #expect(lists.hideable.last?.name == "Name of com.closed.App")

        let second = await store(defaults: defaults)
        #expect(second.hiddenApps == ["com.apple.Music", "com.microsoft.teams", "com.closed.App"])
        second.setHidden(false, bundleID: "com.apple.Music")
        let shown = ShortcutAddMenuItems.recordAppLists(playing: playing, meeting: meeting, store: second, name: name)
        #expect(shown.playing.map(\.bundleID) == ["com.apple.Music", "us.zoom.xos"])

        second.showAllHiddenApps()
        #expect(second.hiddenApps.isEmpty)
        second.setHidden(true, bundleID: "us.zoom.xos")
        #expect(SettingsPaneScope.shortcuts.resetKeys(features: .all).contains(ShortcutStore.hiddenAppsKey))
        for key in SettingsPaneScope.shortcuts.resetKeys(features: .all) { defaults.removeObject(forKey: key) }
        second.reload()
        #expect(second.hiddenApps.isEmpty)
    }

    @Test("an unreadable saved list falls back to the defaults, and duplicates collapse")
    func decoding() {
        #expect(LibraryShortcut.decode("not json") == nil)
        let twice = LibraryShortcut.encode([.of(.link), .of(.link), .app(bundleID: "x.y", name: "X")])
        #expect(twice.flatMap(LibraryShortcut.decode)?.map(\.id) == ["link", "app.x.y"])
    }

    @Test("where the Library row shows: sidebar tiles on or off, sidebar shown or hidden, and the picker")
    func placementTable() {
        typealias Mode = LibraryPageShortcuts
        let rows: [(inSidebar: Bool, sidebarVisible: Bool, mode: Mode, row: Bool)] = [
            (true, true, .never, false), (true, true, .whenSidebarHidden, false), (true, true, .always, true),
            (true, false, .never, false), (true, false, .whenSidebarHidden, true), (true, false, .always, true),
            (false, true, .never, false), (false, true, .whenSidebarHidden, true), (false, true, .always, true),
            (false, false, .never, false), (false, false, .whenSidebarHidden, true), (false, false, .always, true),
        ]
        for r in rows {
            #expect(ShortcutStore.showsLibraryRow(inSidebar: r.inSidebar, sidebarVisible: r.sidebarVisible, placement: r.mode) == r.row,
                    "\(r)")
        }
    }

    @Test("Hide Shortcuts hides the place it was used in")
    func hidingIsPerPlace() async {
        let shortcuts = await store()
        ShortcutHiding.hide(.sidebar, in: shortcuts)
        #expect(!shortcuts.inSidebar && shortcuts.libraryPage == .whenSidebarHidden)
        #expect(!shortcuts.showsInSidebar && shortcuts.showsOnLibraryPage(sidebarVisible: true))
        #expect(!shortcuts.showsNowhere(sidebarVisible: true))
        ShortcutHiding.hide(.libraryPage, in: shortcuts)
        #expect(shortcuts.libraryPage == .never)
        #expect(shortcuts.showsNowhere(sidebarVisible: true), "both places off: the Library menu offers them back")
        shortcuts.setInSidebar(true)
        #expect(!shortcuts.showsNowhere(sidebarVisible: true), "the sidebar shows them")
    }

    @Test("a window short enough starts the sidebar section closed until the user opens it")
    func collapse() {
        #expect(ShortcutStore.isCollapsed(choice: nil, windowIsShort: true))
        #expect(!ShortcutStore.isCollapsed(choice: nil, windowIsShort: false))
        #expect(!ShortcutStore.isCollapsed(choice: false, windowIsShort: true))
    }
}

@MainActor
@Suite("Link in the search field", .serialized)
struct SearchLinkTests {
    private func makeModel(fetcher: (any LinkFetcher)? = nil, ytDlp: (@MainActor () -> String?)? = nil) -> AppModel {
        AppModel(bootstrap: AppBootstrap(
            mode: .test,
            library: makeTempLibraryURL("search-link"),
            defaultsOverride: temporaryDefaults(),
            sideEffects: [],
            filePicker: TestFilePicker(),
            clock: ContinuousClock(),
            linkFetcher: fetcher,
            linkToolsStandIns: LinkToolsController.StandIns(ytDlp: ytDlp)
        ))
    }

    @Test("a link query routes to the link page; plain words and an unsupported address search as before")
    func routing() {
        let model = makeModel()
        model.search("https://youtu.be/dQw4w9WgXcQ")
        #expect(model.searchLink?.absoluteString == "https://youtu.be/dQw4w9WgXcQ")

        model.search("budget meeting")
        #expect(model.searchLink == nil)

        model.search("https://localhost/not-a-site")
        #expect(model.searchLink == nil)

        model.search("two words https://youtu.be/dQw4w9WgXcQ")
        #expect(model.searchLink == nil)
    }

    @Test("a build without link ingestion never shows the link page")
    func gated() {
        let model = AppModel(bootstrap: AppBootstrap(
            mode: .test,
            library: makeTempLibraryURL("search-link-gated"),
            defaultsOverride: temporaryDefaults(),
            sideEffects: [],
            filePicker: TestFilePicker(),
            clock: ContinuousClock(),
            enabledFeaturesOverride: Set(ParolaFeature.allCases).subtracting([.youtube])
        ))
        model.search("https://youtu.be/dQw4w9WgXcQ")
        #expect(model.searchLink == nil)
    }

    @Test("Return runs the link sheet's run and clears the field")
    func returnRunsTheSheetsRun() async throws {
        let fixture = try makeLinkFixtureWAV()
        defer { try? FileManager.default.removeItem(at: fixture) }
        try await withMocksCleared([.transcriber]) {
            await MockTranscriberRegistry.shared.install(engineID: nil, response: MockTranscriberResponse(
                segments: [TranscriptSegmentSeed(start: 0, end: 1, text: "words")]
            ))
            let gate = FetchGate()
            defer { Task { await gate.open() } }
            let fetcher = ScriptedLinkFetcher(fixture: fixture, gate: gate)
            let model = makeModel(fetcher: fetcher, ytDlp: { "/usr/bin/true" })

            model.search("https://youtu.be/dQw4w9WgXcQ")
            model.submitSearchLink(on: .transcript)

            await waitUntil { fetcher.fetches == 1 }
            #expect(model.searchQuery.isEmpty && model.searchLink == nil)
            await gate.open()
        }
    }

    @Test("Return on a plain query does nothing to the link run")
    func returnOnWordsIsSearch() {
        let fetcher = ScriptedLinkFetcher(fixture: URL(fileURLWithPath: "/dev/null"))
        let model = makeModel(fetcher: fetcher)
        model.search("budget")
        model.submitSearchLink(on: .transcript)
        #expect(fetcher.fetches == 0 && model.searchQuery == "budget")
    }

    @Test("Return in another page's search leaves the link alone, and with yt-dlp missing starts nothing and keeps the field")
    func returnGuards() {
        let fetcher = ScriptedLinkFetcher(fixture: URL(fileURLWithPath: "/dev/null"))
        let ytDlp = YtDlpPathBox("/usr/bin/true")
        let model = makeModel(fetcher: fetcher, ytDlp: { ytDlp.path })
        model.search("https://youtu.be/dQw4w9WgXcQ")

        model.submitSearchLink(on: .batch)
        #expect(fetcher.fetches == 0 && model.searchLink != nil, "a Batch filter's Return is not the Library's link")

        ytDlp.path = nil
        model.submitSearchLink(on: .transcript)
        #expect(fetcher.fetches == 0 && model.searchQuery == "https://youtu.be/dQw4w9WgXcQ" && model.phase == .idle)
    }

    @Test("a link already in the library lists its entries, newest first, and Return opens instead of transcribing")
    func alreadyInLibrary() async throws {
        let model = makeModel()
        func add(_ source: String?, label: String) async throws -> LibraryEntry {
            let transcript = Transcript(
                segments: [TranscriptSegment(id: 0, start: 0, end: 1, text: label)], language: "en", modelName: "tiny",
                sourceURL: source.flatMap(URL.init(string:))
            )
            return try await model.library.add(transcript: transcript, audioSource: nil)
        }
        let older = try await add("https://www.youtube.com/watch?v=abc123", label: "older")
        _ = try await add(nil, label: "no link")
        let newer = try await add("https://youtu.be/abc123", label: "newer")
        try ParolaDocument.updateManifest(at: older.bundleURL) { $0.createdAt = Date(timeIntervalSinceNow: -86_400) }
        await model.refreshLibraryAndWait()

        model.search("https://youtube.com/shorts/abc123")
        #expect(model.searchLinkMatches.map(\.id) == [newer.id, older.id])

        model.search("https://youtu.be/other")
        #expect(model.searchLinkMatches.isEmpty)
    }

    @Test("a dropped link the library already has follows the duplicate setting", arguments: DuplicateImportPolicy.allCases)
    func droppedLinkAlreadyInLibrary(policy: DuplicateImportPolicy) async throws {
        let fixture = try makeLinkFixtureWAV()
        defer { try? FileManager.default.removeItem(at: fixture) }
        try await withMocksCleared([.transcriber]) {
            await MockTranscriberRegistry.shared.install(engineID: nil, response: MockTranscriberResponse(
                segments: [TranscriptSegmentSeed(start: 0, end: 1, text: "words")]
            ))
            let gate = FetchGate()
            defer { Task { await gate.open() } }
            let fetcher = ScriptedLinkFetcher(fixture: fixture, gate: gate)
            let model = makeModel(fetcher: fetcher, ytDlp: { "/usr/bin/true" })
            let known = try await model.library.add(
                transcript: Transcript(
                    segments: [TranscriptSegment(id: 0, start: 0, end: 1, text: "known")], language: "en", modelName: "tiny",
                    sourceURL: URL(string: "https://youtu.be/abc123")
                ),
                audioSource: nil
            )
            await model.refreshLibraryAndWait()
            model.settings.duplicateImportPolicy = policy

            model.takeLinks([URL(string: "https://www.youtube.com/watch?v=abc123")!], behindMedia: false)

            switch policy {
            case .openExisting:
                await waitUntil { model.selectedEntryID == known.id }
                #expect(fetcher.fetches == 0 && !model.youtubeSheetOpen)
            case .alwaysAsk:
                #expect(model.youtubeSheetOpen && fetcher.fetches == 0)
                #expect(model.linkQueue.takePrefill().first?.absoluteString == "https://www.youtube.com/watch?v=abc123")
            case .transcribeAgain:
                await waitUntil { fetcher.fetches == 1 }
                #expect(!model.youtubeSheetOpen)
            }
            await gate.open()
        }
    }
}

@MainActor
private final class YtDlpPathBox {
    var path: String?

    init(_ path: String?) {
        self.path = path
    }
}

@MainActor
@Suite("Record an app shortcut", .serialized)
struct AppShortcutTests {
    private func makeModel() -> AppModel {
        AppModel(skipBootstrap: true, defaults: temporaryDefaults(), libraryURL: makeTempLibraryURL("app-shortcut"))
    }

    @Test("a closed app is refused with Open <app> first, and nothing records")
    func closedAppIsRefused() {
        let model = makeModel()
        model.appIsRunning = { _ in false }

        model.run(.app(bundleID: "us.zoom.xos", name: "Zoom"))

        guard case .failed(let message) = model.phase else {
            Issue.record("expected a failure, got \(model.phase)")
            return
        }
        #expect(message.contains("Zoom") && message.contains("first"))
        #expect(model.activeTake == nil && model.pendingCaptureBundleIDs == nil)
    }

    @Test("an open app starts a system-audio take scoped to it, filed as a meeting")
    func openAppRecordsOnlyThatApp() async throws {
        let fixture = try makeLinkFixtureWAV()
        defer { try? FileManager.default.removeItem(at: fixture) }
        try await withMocksCleared(.audioSource) {
            await MockAudioSourceRegistry.shared.install(kind: .system, fixtureURL: fixture)
            let model = makeModel()
            model.appIsRunning = { $0 == "us.zoom.xos" }

            model.run(.app(bundleID: "us.zoom.xos", name: "Zoom"))

            #expect(model.activeTake?.captureTargets == ["us.zoom.xos"])
            #expect(model.activeTake?.category == .meeting)
            #expect(model.activeTake?.sourceAppBundleID == "us.zoom.xos")
            model.cancelCurrentWork()
        }
    }

    @Test("a recording shortcut can't run while a take is up")
    func unavailableDuringATake() async throws {
        let fixture = try makeLinkFixtureWAV()
        defer { try? FileManager.default.removeItem(at: fixture) }
        try await withMocksCleared(.audioSource) {
            await MockAudioSourceRegistry.shared.install(kind: .system, fixtureURL: fixture)
            let model = makeModel()
            model.run(.of(.systemAudio))
            #expect(model.activeTake != nil)
            #expect(!model.isAvailable(.of(.systemAudio)) && !model.isAvailable(.of(.microphone)))
            #expect(model.isAvailable(.of(.openFiles)))
            model.cancelCurrentWork()
        }
    }
}
