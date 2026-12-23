import AppKit
import SwiftUI
import Testing
@testable import Parola
import ParolaCore
import ParolaDictation
import ParolaTestSupport

@MainActor
@Suite("Settings control names", .serialized)
struct SettingsControlNamesTests {
    private static let controlRoles: Set<String> = [
        NSAccessibility.Role.checkBox.rawValue,
        NSAccessibility.Role.popUpButton.rawValue,
        NSAccessibility.Role.menuButton.rawValue,
        NSAccessibility.Role.radioGroup.rawValue,
        NSAccessibility.Role.slider.rawValue,
    ]

    /// The panes left out open the microphone, start the updater or run yt-dlp as they appear.
    private static let walkedRoutes = SettingsRoute.allCases.filter {
        ![.microphone, .updates, .integrations, .localModels].contains($0)
    }

    @ViewBuilder
    private func pane(_ route: SettingsRoute) -> some View {
        switch route {
        case .general: GeneralPane()
        case .customization: CustomizationPane()
        case .watchedFolders: WatchedFoldersPane()
        case .recordMeetings: RecordMeetingsPane()
        case .shortcuts: ShortcutsPane()
        case .liveCaptions: LiveCaptionsPane()
        case .dictation: DictationPane()
        case .snippets: SnippetsPane()
        case .words: WordsPane()
        case .transcriptionDefaults: TranscriptionDefaultsPane()
        case .translation: TranslationPane()
        case .readAloud: ReadAloudPane()
        case .people: PeoplePane()
        case .ignoredSegments: IgnoredSegmentsPane()
        case .exportFormats: ExportFormatsPane()
        case .batchExport: BatchExportSettingsPane()
        case .autoExport: AutoExportPane()
        case .sendTo: SendToPane()
        case .aiServices: AIServicesPane()
        case .prompts: PromptsPane()
        case .automation: AutomationPane()
        case .advanced: AdvancedPane()
        case .microphone, .updates, .integrations, .localModels: EmptyView()
        }
    }

    @Test("every switch, pop-up and slider on a Settings pane has a VoiceOver name")
    func everyControlIsNamed() {
        let model = AppModel(bootstrap: AppBootstrap(
            mode: .test, library: makeTempLibraryURL("settings-names"), defaultsOverride: temporaryDefaults(),
            sideEffects: [], filePicker: TestFilePicker(), clock: ContinuousClock()
        ))
        model.ruleLists.ignoredSegmentRules = [IgnoredSegmentRule(pattern: "uh")]
        model.ruleLists.wordRules = [FindReplaceRule(find: "magazzino", replace: "deposito")]
        model.ruleLists.snippets = [Snippet(trigger: "brb", replacement: "be right back")]
        model.delivery.setDestinations([.obsidianFolder(ObsidianVaultFolderDestination(
            name: "Vault", autoSend: false, vaultBookmark: Data([0x01]), vaultPath: "/tmp/parola-settings-names/Vault"
        ))])
        let captions = LiveCaptionsController(showsPanel: false)
        var walked = 0
        for route in Self.walkedRoutes {
            let hosted = HostedWindow(
                ScrollView { pane(route).padding() }
                    .environment(model)
                    .environment(captions)
                    .environment(\.opensSettingsFolds, true),
                width: 900, height: 2400
            )
            defer { hosted.close() }
            let controls = HostedAccessibility.elements(in: hosted.host).filter { Self.controlRoles.contains($0.role ?? "") }
            walked += controls.count
            for control in controls where control.name == nil {
                Issue.record("\(route.rawValue): unnamed \(control.role ?? "control") \(control.identifier ?? "")")
            }
            expectSwitchesToSpeak(hosted, in: route.rawValue)
        }
        #expect(walked > 60, "the walk found \(walked) controls; the panes didn't render")
    }

    /// A switch with its own label is an element VoiceOver can press. Behind a hidden label the control is left without a name, and the element
    /// in its place has to bring a press: it is pressed here twice, so the setting ends as it was.
    private func expectSwitchesToSpeak(_ hosted: HostedWindow, in place: String) {
        let elements = HostedAccessibility.elements(in: hosted.host)
        for element in elements where element.name == nil {
            guard let control = element.object as? NSSwitch else { continue }
            let spoken = elements.first {
                $0.role == NSAccessibility.Role.checkBox.rawValue && !($0.object is NSSwitch) && $0.frame.intersects(element.frame)
            }
            #expect(spoken?.name != nil, "\(place): a switch has no name")
            guard control.isEnabled, let leaf = spoken?.identifier else { continue }
            let before = control.state
            HostedAccessibility.press(endingWith: leaf, in: hosted.host)
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
            #expect(control.state != before, "\(place): VoiceOver can't press \(leaf)")
            HostedAccessibility.press(endingWith: leaf, in: hosted.host)
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
    }

    @Test("every switch on a sheet or a popover can be pressed by VoiceOver")
    func sheetSwitchesSpeak() {
        let model = AppModel(skipBootstrap: true, defaults: temporaryDefaults(), libraryURL: makeTempLibraryURL("sheet-switches"))
        model.transcript = Transcript(
            segments: [TranscriptSegment(id: 0, start: 0, end: 1, text: "Hello.", speaker: "Ada")], language: "en", modelName: "stub"
        )
        model.settings.hidesPersonalData = true
        model.openExportSheet()
        let folder = WatchedFolder(bookmark: Data([0x01]), displayPath: "/tmp/parola-sheet-switches")
        let duplicate = DuplicateImport(
            entryID: "entry", entryTitle: "Board meeting", modelName: "stub", createdAt: Date(), durationSeconds: 61,
            fileURL: URL(fileURLWithPath: "/tmp/Board meeting.m4a"), digest: "digest", translateOverride: nil
        )
        let sheets: [(String, AnyView)] = [
            ("Export", AnyView(ExportSheet())),
            ("Burn", AnyView(BurnStyleSheet())),
            ("Duplicate", AnyView(DuplicateImportSheet(pending: duplicate))),
            ("Online notice", AnyView(RemoteAIAcknowledgementSheet(serviceName: "OpenAI", onAccept: {}, onCancel: {}))),
            ("Watched folder", AnyView(WatchedFolderOptionsSheet(store: model.watchedFolders, folder: folder) {})),
            ("Webhook", AnyView(WebhookDestinationEditor(
                destination: WebhookDestination(name: "Archive", urlText: "https://example.com"), isNew: false, onSave: { _ in }, onCancel: {}
            ))),
            ("Obsidian", AnyView(ObsidianDestinationEditor(
                destination: ObsidianVaultFolderDestination(name: "Vault", vaultBookmark: Data([0x01]), vaultPath: "/tmp/vault"),
                isNew: false, onSave: { _ in }, onCancel: {}
            ))),
            ("Prompt", AnyView(PromptEditor(
                draft: PromptEditDraft(prompt: Prompt(name: "Recap", instructions: "Sum it up.", isBuiltIn: false)),
                onCommit: { _ in }, onDuplicate: { _ in }, onCancel: {}
            ))),
            ("Transcription settings", AnyView(IntakeSettingsPopover())),
            ("Summary options", AnyView(SummaryOptionsPopover())),
        ]
        for (name, sheet) in sheets {
            let hosted = HostedWindow(sheet.environment(model), width: 820, height: 900)
            defer { hosted.close() }
            #expect(HostedAccessibility.elements(in: hosted.host).contains { $0.object is NSSwitch }, "\(name) shows no switch")
            expectSwitchesToSpeak(hosted, in: name)
        }
    }

    /// `.labelsHidden()` on a switch leaves it on screen and takes its press away from VoiceOver: a row uses `SettingToggle` or `SettingSwitch`.
    @Test("no switch in the app hides its label without bringing a press of its own")
    func noSwitchHidesItsLabel() throws {
        let app = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appending(path: "ParolaApp")
        let files = try #require(FileManager.default.enumerator(at: app, includingPropertiesForKeys: nil))
        var read = 0
        for case let file as URL in files where file.pathExtension == "swift" {
            let source = try String(contentsOf: file, encoding: .utf8).replacing(/\n\s*\/\/[^\n]*/, with: "")
            read += 1
            for start in source.ranges(of: /\bToggle\(/).map(\.lowerBound) {
                let chain = Self.modifiers(after: start, in: source)
                #expect(!chain.contains("labelsHidden") || chain.contains("accessibilityAction"), "\(file.lastPathComponent): \(source[start...].prefix(60))")
            }
        }
        #expect(read > 300, "read \(read) files")
    }

    /// The names of the modifiers chained onto the call that starts at `start`.
    private static func modifiers(after start: String.Index, in source: String) -> [String] {
        var names: [String] = [], name = "", depth = 0, isReadingName = false, hasEnded = false
        for character in source[start...] {
            switch character {
            case "(", "{", "[":
                if isReadingName { names.append(name); isReadingName = false }
                depth += 1
                hasEnded = false
            case ")", "}", "]":
                depth -= 1
                if depth < 0 { return names }
                hasEnded = depth == 0
            case "." where depth == 0 && hasEnded:
                name = ""
                isReadingName = true
            case _ where depth > 0 || character.isWhitespace: break
            case _ where isReadingName: name.append(character)
            case _ where hasEnded: return names
            default: break
            }
        }
        return names
    }

    @Test("a Settings row's title names its control, so VoiceOver reads the setting with its state")
    func rowTitlesNameTheirControls() throws {
        let model = AppModel(bootstrap: AppBootstrap(
            mode: .test, library: makeTempLibraryURL("settings-row-names"), defaultsOverride: temporaryDefaults(),
            sideEffects: [], filePicker: TestFilePicker(), clock: ContinuousClock()
        ))
        let expected: [(SettingsRoute, String, String)] = [
            (.general, "General.Toggle.LaunchAtLogin", "Open at login"),
            (.general, "General.Picker.AppVisibility", "Show Parola in"),
            (.transcriptionDefaults, "TranscriptionDefaults.Toggle.Diarize", "Detect speakers"),
            (.automation, "Automation.Toggle.BridgeEnabled", "MCP automation bridge"),
        ]
        for (route, identifier, title) in expected {
            let hosted = HostedWindow(route.pane.environment(model), width: 760, height: 1600)
            defer { hosted.close() }
            let elements = HostedAccessibility.elements(in: hosted.host)
            let match = elements.first { $0.identifier?.hasSuffix(identifier) == true }
            let control = try #require(match, "\(identifier)")
            #expect(control.name == String(localized: String.LocalizationValue(title)), "\(identifier)")
        }
    }

    /// Local Models stays out of the walk above (its `.task` scans the model store), so its Sort chip is checked here.
    @Test("the Local Models sort chip is named for VoiceOver on its own")
    func localModelsSortChipIsNamed() {
        let pane = ModelsSettingsPane()
        let hosted = HostedWindow(pane.sortMenu, width: 80, height: 80)
        defer { hosted.close() }
        let controls = HostedAccessibility.elements(in: hosted.host).filter { Self.controlRoles.contains($0.role ?? "") }
        #expect(controls.isEmpty == false, "the sort chip didn't render")
        for control in controls {
            #expect(control.name != nil, "unnamed \(control.role ?? "control")")
        }
    }
}
