import SwiftUI
import AppKit
import AppIntents
import ParolaCore

@MainActor
private func applyAppAppearance(_ theme: String) {
    let appearance: NSAppearance? = switch theme {
    case "light": NSAppearance(named: .aqua)
    case "dark":  NSAppearance(named: .darkAqua)
    default:      nil
    }
    NSApp.appearance = appearance
}

func parolaLinkHost(_ url: URL) -> String {
    (url.host ?? url.path.split(separator: "/").first.map(String.init) ?? "").lowercased()
}

@MainActor
func handleParolaOpen(_ url: URL, model: AppModel) {
    model.introduction.defer()
    if url.isFileURL {
        model.collectOpenedFile(url)
        return
    }
    guard let link = ParolaLink(url: url, scheme: AppVariant.current.urlScheme) else { return }
    switch link {
    case .transcribe(let path):
        model.transcribe(fileURL: URL(fileURLWithPath: (path as NSString).expandingTildeInPath))
    case .dictate:
        guard model.features.isEnabled(.dictation) else { return }
        model.automationConsent.links.authorise(.dictate, at: url) { [weak model] in model?.startDictationFromIntent() }
    case .stop:
        guard model.features.isEnabled(.dictation) else { return }
        model.stopDictationFromIntent()
    case .record(let title):
        startTake(.microphone, titled: title, for: url, in: model)
    case .meeting(let title):
        startTake(.systemAudio, titled: title, for: url, in: model)
    case .search(let query):
        if let query {
            if model.libraryFilter == .dictation { model.libraryFilter = nil }
            model.search(query)
        } else {
            model.goHome()
        }
        model.focusLibrarySearch()
    case .settings(let pane):
        NSApp.activate(ignoringOtherApps: true)
        if let pane {
            model.openSettings(route: SettingsRoute(resolving: pane) ?? .general)
        } else {
            model.showSettingsWindow()
        }
    case .open(let entryID, let seconds, let tab):
        Task { @MainActor in
            guard (try? await model.library.load(entryID)) != nil else {
                ParolaLog.notice(.appLifecycle, "a parola link named an entry the library does not hold")
                return
            }
            guard (try? await model.openEntry(entryID)) != nil, model.selectedEntryID == entryID else { return }
            if let seconds {
                model.seekTo(seconds: seconds)
            } else if let tab {
                model.setTranscriptPaneMode(tab)
            }
        }
    }
}

@MainActor
private func startTake(_ source: AppModel.RecordSource, titled title: String?, for url: URL, in model: AppModel) {
    let start: @MainActor () -> Void = { [weak model] in
        guard let model else { return }
        guard !model.recordingActive else {
            model.showStage()
            return
        }
        switch source {
        case .microphone: model.startRecording(source: .microphone, wantsTranscript: true)
        case .systemAudio: model.startMeetingRecording()
        }
        if let title { model.renameTake(title) }
    }
    guard model.canStartTake(source) else { return start() }
    model.automationConsent.links.authorise(source == .microphone ? .record : .meeting, at: url, start: start)
}

@main
struct ParolaApp: App {
    @State private var model: AppModel
    @State private var liveCaptions = LiveCaptionsController()
    @State private var scratchpad = ScratchpadController()
    @State private var meetingCSV: MeetingCSVController
    @State private var programs: ProgramConnections?
    @State private var systemShortcuts = SystemShortcut.allCases.map { SystemShortcutController($0) }
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    init() {
        FileDescriptorLimit.raise()
        let bootstrap = AppBootstrap.test(from: CommandLine.arguments) ?? .normal
        OneRunningCopy.handOverIfAnotherCopyRuns(bootstrap: bootstrap)
        // First, so everything AppModel.init reaches happens inside the sink's lifetime.
        DiagnosticsInstaller.installIfWanted(sideEffects: bootstrap.sideEffects)
        DefaultsStore.current = bootstrap.defaults
        ManagedConfiguration.userSettingsStore = bootstrap.defaults
        // Must precede AppModel: a managed launch resolves its engine choices against ModelStore.shared.
        ModelStore.sharedDirectoryOverride = bootstrap.models
        Trash.useFolder(bootstrap.trashFolder)
        let isTestHost = TestHostSandbox.isTestHost(ProcessInfo.processInfo.environment)
        LiveAudioSourceFactory.refuseRealMicrophone(isTestHost)
        LiveAudioSourceFactory.refuseRealSystemAudio(isTestHost)
        RealDownloads.refuse(isTestHost)
        ModelStore.sharedFreeSpaceOverride = bootstrap.freeSpace
        LibraryStore.sharedLibraryOverride = bootstrap.library
        let m = AppModel(bootstrap: bootstrap)
        let lc = LiveCaptionsController()
        m.liveCaptions = lc
        let sp = ScratchpadController()
        sp.model = m
        if m.mode == .test { sp.pasteboard = NSPasteboard(name: NSPasteboard.Name("app.parola.test.scratchpad")) }
        m.scratchpad = sp
        m.registerIntentPerformers()
        AppDelegate.launchModel = m
        _model = State(initialValue: m)
        _liveCaptions = State(initialValue: lc)
        _scratchpad = State(initialValue: sp)
        _meetingCSV = State(initialValue: MeetingCSVController(model: m))
        _programs = State(initialValue: ProgramConnections.make(for: bootstrap, server: AutomationPane.resolvedBinaryPath))
    }

    var body: some Scene {
        WindowGroup(id: MainWindowScene.id) {
            ContentView()
                .id(model.themeRevision)
                .tipsWindow(model)
                .demoPlayback()
                .tint(DS.Color.accent)
                .environment(model)
                .serifTranscript(model.settings.serifTranscript)
                .transcriptTextStep(model.settings.transcriptTextSizeStep)
                .environment(liveCaptions)
                .environment(\.programConnections, programs)
                .frame(minWidth: MainWindowLayout.minimumWidth, minHeight: MainWindowLayout.minimumHeight)
                .bindsEntryWindowOpening(to: model)
                .bindsMainWindowOpening(to: model)
                .meetingCSVImportSheet(meetingCSV)
                .onAppear {
                    model.liveCaptions = liveCaptions
                    appDelegate.bind(model: model)
                    applyAppAppearance(model.settings.appTheme)
                    systemShortcuts.forEach { $0.bind(model) }
                }
                .onChange(of: model.settings.appTheme) { _, newValue in
                    applyAppAppearance(newValue)
                }
        }
        // .hiddenTitleBar draws no scroll edge effect under the toolbar; ContentView removes the title instead.
        .windowStyle(.automatic)
        .windowToolbarStyle(.unified(showsTitle: false))
        .windowResizability(.contentSize)
        .defaultSize(width: 1180, height: 760)
        // AppDelegate takes every opened file and link; a scene that matched one would open a window of its own.
        .handlesExternalEvents(matching: [])
        .commands {
            CommandGroup(replacing: .appInfo) {
                AppInfoWindowCommands()
            }
            CommandGroup(replacing: .help) {
                HelpWindowCommands(model: model)
            }
            CommandGroup(replacing: .newItem) {
                FileCommands(model: model)
            }
            CommandGroup(after: .newItem) {
                MeetingCSVCommands(model: model, csv: meetingCSV)
                LibraryRowCommands(model: model)
            }
            SidebarCommands()
            CommandGroup(after: .sidebar) {
                ViewCommands(model: model)
            }
            CommandGroup(after: .sidebar) {
                ListOptionsCommands()
            }
            CommandGroup(after: .sidebar) {
                GoCommands(model: model)
            }
            CommandGroup(after: .textEditing) {
                EditCommands(model: model)
            }
            if RecordControl.primarySource(features: model.features) != nil {
                CommandMenu("Recording") {
                    RecordingCommands(model: model)
                }
            }
            CommandMenu("Playback") {
                PlaybackCommands(model: model)
            }
            if model.features.isEnabled(.dictation) {
                CommandMenu("Dictation") {
                    DictationCommands(model: model, scratchpad: scratchpad)
                }
            }
            if model.features.isEnabled(.liveCaptions) {
                CommandMenu("Captions") {
                    CaptionsCommands(model: model, liveCaptions: liveCaptions)
                }
            }
            CommandMenu("Transcript") {
                TranscriptCommands(model: model)
            }
            CommandGroup(after: .windowArrangement) {
                WindowCommands(model: model)
            }
        }

        Settings {
            SettingsView()
                .tint(DS.Color.accent)
                .environment(model)
                .environment(liveCaptions)
                .environment(\.programConnections, programs)
                .frame(minWidth: 880, idealWidth: 900, maxWidth: .infinity, minHeight: 600, idealHeight: 640, maxHeight: .infinity)
                .preferredColorScheme(model.settings.preferredColorScheme)
                .bindsMainWindowOpening(to: model)
                .background(SettingsWindowMarker())
        }

        // No .id(themeRevision) here: re-identifying the view would release a live window's session.
        WindowGroup("Transcript", id: EntryWindowScene.id, for: LibraryEntry.ID.self) { $entryID in
            EntryWindowView(entryID: entryID)
                .tipsWindow(model)
                .tint(DS.Color.accent)
                .environment(model)
                .serifTranscript(model.settings.serifTranscript)
                .transcriptTextStep(model.settings.transcriptTextSizeStep)
                .preferredColorScheme(model.settings.preferredColorScheme)
                .bindsMainWindowOpening(to: model)
        }
        .defaultSize(width: 900, height: 640)
        .handlesExternalEvents(matching: [])

        Window("About Parola", id: AboutWindowScene.id) {
            AboutWindow()
                .tint(DS.Color.accent)
                .environment(model)
                .preferredColorScheme(model.settings.preferredColorScheme)
                .windowMinimizeBehavior(.disabled)
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentSize)
        .restorationBehavior(.disabled)
        .commandsRemoved()
        .handlesExternalEvents(matching: [])

        Window("Acknowledgements", id: AcknowledgementsWindowScene.id) {
            AcknowledgementsWindow()
                .tint(DS.Color.accent)
                .environment(model)
                .preferredColorScheme(model.settings.preferredColorScheme)
        }
        .defaultSize(width: 620, height: 640)
        .restorationBehavior(.disabled)
        .commandsRemoved()
        .handlesExternalEvents(matching: [])

        Window("Keyboard Shortcuts", id: ShortcutsWindowScene.id) {
            ShortcutsWindow()
                .tint(DS.Color.accent)
                .environment(model)
                .preferredColorScheme(model.settings.preferredColorScheme)
        }
        .windowResizability(.contentSize)
        .restorationBehavior(.disabled)
        .commandsRemoved()
        .handlesExternalEvents(matching: [])

        Window("Ask Library", id: AskLibraryWindowScene.id) {
            AskLibraryWindow()
                .tint(DS.Color.accent)
                .environment(model)
                .serifTranscript(model.settings.serifTranscript)
                .transcriptTextStep(model.settings.transcriptTextSizeStep)
                .preferredColorScheme(model.settings.preferredColorScheme)
                .bindsMainWindowOpening(to: model)
        }
        .defaultSize(width: 640, height: 620)
        .restorationBehavior(.disabled)
        .commandsRemoved()
        .handlesExternalEvents(matching: [])

        Window("Mini Player", id: "mini-player") {
            MiniPlayerWindow()
                .environment(model)
                .bindsMainWindowOpening(to: model)
        }
        .windowStyle(.plain)
        .windowLevel(.floating)
        .windowBackgroundDragBehavior(.enabled)
        .windowResizability(.contentSize)
        .defaultWindowPlacement { content, context in
            let size = content.sizeThatFits(.unspecified)
            let visible = context.defaultDisplay.visibleRect
            let inset = DS.Spacing.large
            return WindowPlacement(
                CGPoint(x: visible.maxX - size.width - inset, y: visible.maxY - size.height - inset),
                size: size
            )
        }
        .handlesExternalEvents(matching: [])
    }
}

struct ParolaShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: OpenLastTranscriptIntent(),
            phrases: [
                "Open my last \(.applicationName) transcript",
                "Show last transcript in \(.applicationName)"
            ],
            shortTitle: "Open Last Transcript",
            systemImageName: "doc.text"
        )
        AppShortcut(
            intent: StartDictationIntent(),
            phrases: ["Start \(.applicationName) dictation"],
            shortTitle: "Start Dictation",
            systemImageName: "keyboard"
        )
        AppShortcut(
            intent: StopDictationIntent(),
            phrases: ["Stop \(.applicationName) dictation"],
            shortTitle: "Stop Dictation",
            systemImageName: "stop.circle"
        )
        AppShortcut(
            intent: StartRecordingIntent(),
            phrases: ["Start recording in \(.applicationName)"],
            shortTitle: "Start Recording",
            systemImageName: "record.circle"
        )
        AppShortcut(
            intent: StopRecordingIntent(),
            phrases: ["Stop recording in \(.applicationName)"],
            shortTitle: "Stop Recording",
            systemImageName: "stop.circle"
        )
        AppShortcut(
            intent: TranscribeFileIntent(),
            phrases: ["Transcribe a file with \(.applicationName)"],
            shortTitle: "Transcribe File",
            systemImageName: "waveform"
        )
        AppShortcut(
            intent: SummarizeLastTranscriptIntent(),
            phrases: ["Summarize my last \(.applicationName) transcript"],
            shortTitle: "Summarize Last Transcript",
            systemImageName: "text.line.3.summary"
        )
        AppShortcut(
            intent: SearchTranscriptsIntent(),
            phrases: ["Search \(.applicationName) transcripts"],
            shortTitle: "Search Transcripts",
            systemImageName: "magnifyingglass"
        )
        AppShortcut(
            intent: GetTranscriptSummaryIntent(),
            phrases: ["Get a \(.applicationName) summary"],
            shortTitle: "Get Summary",
            systemImageName: "text.line.3.summary"
        )
    }
}
