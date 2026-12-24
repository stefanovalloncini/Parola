import SwiftUI
import AppKit
import ParolaCore

// One view per menu: a predicate read inline in `.commands` makes the whole App scene depend on it.

struct AppInfoCommands: View {
    let showAbout: () -> Void

    var body: some View {
        Button("About Parola", action: showAbout)
        Button("Check for Updates…") { SparkleUpdater.shared.checkForUpdates() }
            .disabled(!SparkleUpdater.feedURLConfigured)
            .axLeaf("Menu.App.CheckForUpdates")
    }
}

/// The App can't read `openWindow`; a command view can.
struct AppInfoWindowCommands: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        AppInfoCommands { openWindow(id: AboutWindowScene.id) }
    }
}

struct HelpWindowCommands: View {
    let model: AppModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        HelpCommands(model: model) { openWindow(id: ShortcutsWindowScene.id) }
    }
}

struct HelpCommands: View {
    let model: AppModel
    let showShortcuts: () -> Void

    var body: some View {
        Button("Show Introduction") { model.restartIntroduction() }
            .disabled(model.introduction.isPresented || model.recordingActive || model.phase.isRun || model.takeTranscription != nil)
        Button("What's New in Parola") {
            model.bringMainWindowForward()
            model.introduction.whatsNew.show()
        }
        .disabled(model.introduction.isPresented || model.introduction.whatsNew.latest == nil)
        .axLeaf("Menu.Help.WhatsNew")
        Divider()
        Button("Keyboard Shortcuts…", action: showShortcuts)
            .keyboardShortcut("/", modifiers: [.command])
        Button("Copy Model Details") { model.copyModelDetails() }
            .axLeaf("Menu.Help.CopyModelDetails")
        Button("Send Feedback") { NSWorkspace.shared.open(SupportLinks.feedback) }
        Button("Export Diagnostics…") {
            Task {
                do {
                    try await model.exportDiagnostics()
                } catch {
                    model.phase = .failed(
                        message: AppModel.diagnosticsExportFailureMessage(for: error)
                    )
                }
            }
        }
    }
}

/// The shortcut buttons again, by name, so Help's menu search finds them; none has a key equivalent.
struct FileShortcutsMenu: View {
    let model: AppModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let items = model.shortcuts.items
        if !items.isEmpty {
            Menu("Shortcuts") {
                ForEach(items) { shortcut in
                    Button(shortcut.title(appName: shortcut.displayName(in: model))) {
                        model.showMainWindow { openWindow(id: MainWindowScene.id) }
                        model.run(shortcut)
                    }
                    .disabled(!model.isAvailable(shortcut) || model.introduction.isPresented)
                    .axLeaf("Menu.File.Shortcut.\(shortcut.id)")
                }
            }
            .axLeaf("Menu.File.Shortcuts")
        }
    }
}

struct FileCommands: View {
    let model: AppModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        if model.features.isEnabled(.micRecording) {
            Button("New Recording") { record(.microphone) }
                .keyboardShortcut("n")
                .disabled(!model.canStartTake(.microphone) || model.introduction.isPresented)
                .axLeaf("Menu.File.NewRecording")
        }
        if model.features.isEnabled(.meetings) {
            Button("New System Audio Recording") { record(.systemAudio) }
                .keyboardShortcut("n", modifiers: [.command, .option])
                .disabled(!model.canStartTake(.systemAudio) || model.introduction.isPresented)
                .axLeaf("Menu.File.NewSystemAudioRecording")
        }
        if RecordControl.primarySource(features: model.features) != nil {
            Divider()
        }
        Button(NewMenuCommand.openFiles.title) { model.presentOpenPanel(into: model.menuIntakeFolder) }
            .keyboardShortcut("o")
            .disabled(model.introduction.isPresented)
            .axLeaf("Menu.File.OpenFiles")
        if model.features.isEnabled(.youtube) {
            Button(NewMenuCommand.transcribeLink.title) {
                model.showMainWindow { openWindow(id: MainWindowScene.id) }
                model.openLinkSheet(prefill: nil)
            }
            .disabled(model.introduction.isPresented)
            .axLeaf("Menu.File.TranscribeLink")
        }
        if model.features.isEnabled(.batch) {
            Button(NewMenuCommand.addToQueue.title) {
                model.showMainWindow { openWindow(id: MainWindowScene.id) }
                model.presentBatchOpenPanel()
            }
            .disabled(model.introduction.isPresented)
            .axLeaf("Menu.File.BatchTranscribe")
            Button("New Multi-Track Transcript…") {
                model.showMainWindow { openWindow(id: MainWindowScene.id) }
                model.presentConversationSheet()
            }
            .disabled(model.introduction.isPresented)
            .axLeaf("Menu.File.NewMultiTrackTranscript")
            Button(model.batchQueuePaused ? "Resume Queue" : "Pause Queue") {
                if model.batchQueuePaused { model.resumeBatchQueue() } else { model.pauseBatchQueue() }
            }
            .disabled(!(model.batchQueuePaused || model.canPauseBatchQueue) || model.introduction.isPresented)
            .axLeaf("Menu.File.PauseQueue")
        }
        Button("New Folder…") {
            model.showMainWindow { openWindow(id: MainWindowScene.id) }
            model.askForNewFolder(.folder)
        }
        .disabled(model.introduction.isPresented)
        .axLeaf("Menu.File.NewFolder")
        FileShortcutsMenu(model: model)
        Menu("Open Recent") {
            let recents = model.settings.recentFiles
            if recents.isEmpty {
                Text("No Recent Files")
            } else {
                ForEach(recents, id: \.self) { url in
                    Button(url.lastPathComponent) { model.openRecentFile(url) }
                }
                Divider()
                Button("Clear Menu") { model.clearRecentFiles() }
            }
        }
        .disabled(model.introduction.isPresented)
        Button("Save As Parola Document…") { model.saveProjectDocument() }
            .keyboardShortcut("s")
            .disabled(!model.mainTranscriptCommandsEnabled)
    }

    /// From a viewer, Settings or with no window open, the take's Stop still has to be on screen.
    private func record(_ source: AppModel.RecordSource) {
        model.showMainWindow { openWindow(id: MainWindowScene.id) }
        model.startRecordingFromWindow(source: source, menu: true)
    }
}

/// ⌘⏎ stops a take that can still stop, except in the chat composer, where it sends: one key, one owner at a time.
enum CommandReturn {
    static let shortcut = KeyboardShortcut(.return, modifiers: .command)

    nonisolated static func stops(takeCanStop: Bool, composerFocused: Bool) -> Bool {
        takeCanStop && !composerFocused
    }
}

/// What the Recording menu offers for the take as it stands.
struct RecordingMenuState: Equatable {
    var canEnd: Bool
    /// The take is still starting, so ending it cancels it and the item says so.
    var cancels: Bool
    var canCapture: Bool
    var canDiscard: Bool
    var resumes: Bool
    var canShow: Bool
    var canCopyNotice: Bool
    var stopOwnsCommandReturn: Bool

    init(take: RecordingSession?, showsRecording: Bool, composerFocused: Bool) {
        canEnd = TakeRemote.canEnd(take)
        cancels = take?.isArming ?? false
        canCapture = take?.isCapturing ?? false
        canDiscard = TakeRemote.canDiscard(take)
        resumes = take?.isPaused ?? false
        canShow = showsRecording
        canCopyNotice = TakeRemote.offersNotice(take)
        stopOwnsCommandReturn = CommandReturn.stops(takeCanStop: canEnd, composerFocused: composerFocused)
    }
}

/// The take's controls from any page: the calls the Stage, the menu bar item and the pill make.
struct RecordingCommands: View {
    let model: AppModel
    @Environment(\.openWindow) private var openWindow
    @AppStorage(StageNotes.shownKey, store: DefaultsStore.current) private var stageNotesShown = false

    var body: some View {
        let menu = RecordingMenuState(
            take: model.recording, showsRecording: model.stageHoldsTake,
            composerFocused: model.chatComposerHasFocus || model.askLibrary.composerHasKeyboard || model.quickSearch.isPresented
                || model.recording?.notepadHasKeyboard == true
        )
        let _ = RecordingMenuRefresher.shared.menuDrew()
        Button(menu.cancels ? "Cancel Recording" : "Stop Recording") { TakeRemote.stopOrCancel(model, cancels: menu.cancels) }
            .keyboardShortcut(menu.stopOwnsCommandReturn ? CommandReturn.shortcut : nil)
            .disabled(!menu.canEnd)
            .axLeaf("Menu.Recording.Stop")
        Button(menu.resumes ? "Resume" : "Pause") { TakeRemote.togglePause(model) }
            .disabled(!menu.canCapture)
            .axLeaf("Menu.Recording.Pause")
        Button("Add Marker") { TakeRemote.addMarker(model) }
            .keyboardShortcut("b", modifiers: .command)
            .disabled(!menu.canCapture)
            .axLeaf("Menu.Recording.AddMarker")
        let labels = model.offeredMarkerLabels
        if !labels.isEmpty {
            Menu("Add Marker with Label") {
                ForEach(Array(labels.enumerated()), id: \.offset) { index, label in
                    Button(label) { TakeRemote.addMarker(model, label: label) }
                        .axLeaf("Menu.Recording.MarkerLabel.\(index)")
                }
            }
            .disabled(!menu.canCapture)
            .axLeaf("Menu.Recording.AddMarkerWithLabel")
        }
        Button(model.takeMicMuted ? "Unmute Microphone" : "Mute Microphone") { TakeRemote.toggleMicMute(model) }
            .disabled(!menu.canCapture || !model.takeHasMicrophone)
            .axLeaf("Menu.Recording.MuteMicrophone")
        Button("Discard…") {
            Task { await TakeRemote.discard(model, confirm: { await TakeRemote.askToDiscard(model) }) }
        }
        .disabled(!menu.canDiscard)
        .axLeaf("Menu.Recording.Discard")
        Button(model.liveTranscriptPanelShown ? "Hide Live Transcript" : "Show Live Transcript") { model.toggleLiveTranscript() }
        .disabled(!model.liveTranscriptTakeIsOn)
        .axLeaf("Menu.Recording.LiveTranscript")
        let notesInView = stageNotesShown && ContentRoutes.stageIsUp(model)
        Button(notesInView ? "Hide Notes" : "Show Notes") {
            stageNotesShown = !notesInView
            guard stageNotesShown else { return }
            TakeRemote.showParola(model) { model.showMainWindow { openWindow(id: MainWindowScene.id) } }
        }
        .disabled(model.recording?.takesNotes != true)
        .axLeaf("Menu.Recording.Notes")
        Button("Copy Notice for Participants") { TakeRemote.copyParticipantNotice() }
            .disabled(!menu.canCopyNotice)
            .axLeaf("Menu.Recording.CopyNotice")
        if model.settings.showRecordingPill, model.recordingPillHiddenForTake {
            Button("Show Recording Pill") { model.showRecordingPillAgain() }
                .axLeaf("Menu.Recording.ShowPill")
        }
        Divider()
        Button("Show Recording") {
            TakeRemote.showParola(model) { model.showMainWindow { openWindow(id: MainWindowScene.id) } }
        }
        .disabled(!menu.canShow)
        .axLeaf("Menu.Recording.ShowRecording")
    }
}

struct ViewCommands: View {
    @Bindable var model: AppModel
    @AppStorage(InspectorVisibility.preferenceKey, store: DefaultsStore.current) private var inspectorPreference = true
    @AppStorage(InspectorVisibility.forcedAtNarrowWidthKey, store: DefaultsStore.current)
    private var inspectorForcedAtNarrowWidth = false

    @AppStorage(QueueInspectorVisibility.preferenceKey, store: DefaultsStore.current) private var queueInspectorShown = false

    /// Read through the stored values so the menu title follows a toggle made anywhere.
    private var routeInspector: RouteInspector? {
        _ = (inspectorPreference, inspectorForcedAtNarrowWidth, queueInspectorShown)
        return model.routeInspector
    }

    var body: some View {
        @Bindable var settings = model.settings
        Button("Show Transcript") { model.setTranscriptPaneMode(.transcript) }
            .keyboardShortcut("1", modifiers: [.command, .option])
            .disabled(!model.canShow(.transcript) || model.keyWindowIsViewer)
        Button("Show Summary") { model.setTranscriptPaneMode(.summary) }
            .keyboardShortcut("2", modifiers: [.command, .option])
            .disabled(!model.canShow(.summary) || model.keyWindowIsViewer)
        Button("Show Chat") { model.setTranscriptPaneMode(.chat) }
            .keyboardShortcut("3", modifiers: [.command, .option])
            .disabled(!model.canShow(.chat) || model.keyWindowIsViewer)
        Button("Show Notes") { model.setTranscriptPaneMode(.notes) }
            .keyboardShortcut("4", modifiers: [.command, .option])
            .disabled(!model.canShow(.notes) || model.keyWindowIsViewer)
        Divider()
        Toggle("Paragraphs", isOn: layoutBinding(.transcript))
            .keyboardShortcut("1", modifiers: [.command, .control])
            .disabled(!model.mainTranscriptCommandsEnabled)
            .axLeaf("Menu.View.Paragraphs")
        Toggle("Segments", isOn: layoutBinding(.segments))
            .keyboardShortcut("2", modifiers: [.command, .control])
            .disabled(!model.mainTranscriptCommandsEnabled)
            .axLeaf("Menu.View.Segments")
        Divider()
        Toggle("Show Translations Side by Side", isOn: model.translationSideBySideChecked)
            .disabled(!model.hasTranslation)
            .axLeaf("Menu.View.TranslationSideBySide")
        Button("Bigger") { model.changeTranscriptTextSize(by: 1) }
            .keyboardShortcut("+", modifiers: [.command])
            .disabled(!model.transcriptTextSizeCommandsEnabled || !TranscriptTextStep(model.settings.transcriptTextSizeStep).canGrow)
            .axLeaf("Menu.View.Bigger")
        Button("Smaller") { model.changeTranscriptTextSize(by: -1) }
            .keyboardShortcut("-", modifiers: [.command])
            .disabled(!model.transcriptTextSizeCommandsEnabled || !TranscriptTextStep(model.settings.transcriptTextSizeStep).canShrink)
            .axLeaf("Menu.View.Smaller")
        Button("Actual Size") { model.resetTranscriptTextSize() }
            .keyboardShortcut("0", modifiers: [.command])
            .disabled(!model.transcriptTextSizeCommandsEnabled || model.settings.transcriptTextSizeStep == 0)
            .axLeaf("Menu.View.ActualSize")
        Toggle("Show Timestamps", isOn: $settings.showTranscriptTimestamps)
            .axLeaf("Menu.View.ShowTimestamps")
        Toggle("Show Milliseconds", isOn: $settings.showTimestampMilliseconds)
            .disabled(!model.settings.showTranscriptTimestamps)
            .axLeaf("Menu.View.ShowMilliseconds")
        Toggle("Show Favorites Only", isOn: $model.favoritesOnly)
            .disabled(!model.mainTranscriptCommandsEnabled || (!model.favoritesOnly && !model.selectedEntryHasFavorites))
            .axLeaf("Menu.View.FavoritesOnly")
        Button(model.settings.hidesVideo ? "Show Video" : "Hide Video") { model.settings.hidesVideo.toggle() }
            .keyboardShortcut("v", modifiers: [.command, .shift])
            .disabled(!model.mainTranscriptCommandsEnabled || !model.hasVideo)
            .axLeaf("Menu.View.HideVideo")
        // The key goes with the item only while it can run, so ⌃⌘F still reaches the window's own Enter and Exit Full Screen otherwise.
        Button("Enter Full Screen Video") { model.enterFullscreenVideo() }
            .keyboardShortcut(fullscreenVideoEnabled && model.fullscreenVideoOwnsKey ? KeyboardShortcut("f", modifiers: [.command, .control]) : nil)
            .disabled(!fullscreenVideoEnabled)
            .axLeaf("Menu.View.FullScreenVideo")
        Toggle("Subtitle Warnings", isOn: $settings.showSubtitleQC)
            .disabled(!model.mainTranscriptCommandsEnabled || model.settings.transcriptDisplayMode != .segments)
            .axLeaf("Menu.View.SubtitleWarnings")
        Divider()
        Button(InspectorVisibility.commandTitle(showing: routeInspector?.isShown ?? false)) {
            routeInspector?.toggle()
        }
        .keyboardShortcut("i", modifiers: [.command, .shift])
        .disabled(model.keyWindowIsViewer || routeInspector == nil)
        .axLeaf("Menu.View.Inspector")
        Toggle("Always on Top", isOn: $settings.mainWindowAlwaysOnTop)
        MiniPlayerCommand()
    }

    private var fullscreenVideoEnabled: Bool {
        model.mainTranscriptCommandsEnabled && model.canEnterFullscreenVideo
    }

    private func layoutBinding(_ layout: TranscriptDisplayMode) -> Binding<Bool> {
        Binding(
            get: { model.settings.transcriptDisplayMode == layout },
            set: { _ in model.showTranscriptLayout(layout) }
        )
    }
}

struct EditCommands: View {
    let model: AppModel

    var body: some View {
        Button("Search Everything…") { model.toggleQuickSearch() }
            .keyboardShortcut("k", modifiers: [.command])
            .disabled(model.introduction.isPresented)
            .axLeaf("Menu.Edit.SearchEverything")
        Button("Find…") { model.beginFind() }
            .keyboardShortcut("f", modifiers: [.command])
            .disabled(!model.findCommandEnabled)
        Button("Find Next") { model.keyWindowFind.next() }
            .keyboardShortcut("g", modifiers: [.command])
            .disabled(!model.keyWindowFindIsOpen || !model.keyWindowFind.hasMatches)
        Button("Find Previous") { model.keyWindowFind.previous() }
            .keyboardShortcut("g", modifiers: [.command, .shift])
            .disabled(!model.keyWindowFindIsOpen || !model.keyWindowFind.hasMatches)
        Button("Replace All") { model.replaceAllMatches() }
            .keyboardShortcut("e", modifiers: [.command, .option])
            .disabled(!model.transcriptFindBarShows || !model.find.hasMatches || model.keyWindowIsViewer)
        Divider()
        let searchTitle = model.searchMenuTitle
        Button(searchTitle ?? String(localized: "Search Library")) { model.focusLibrarySearch() }
            .keyboardShortcut("f", modifiers: [.command, .option])
            .disabled(model.introduction.isPresented || searchTitle == nil)
            .axLeaf("Menu.Edit.SearchLibrary")
        if model.features.isEnabled(.ai) {
            Button("Ask Library…") { model.openAskLibrary() }
                .keyboardShortcut("a", modifiers: [.command, .shift])
                .disabled(model.introduction.isPresented)
                .axLeaf("Menu.Edit.AskLibrary")
        }
        FocusChatComposerCommand()
        if model.isEditingTranscriptText {
            Divider()
            Toggle("Check Spelling While Typing", isOn: Binding(
                get: { model.transcriptChecksSpelling }, set: { model.transcriptChecksSpelling = $0 }
            ))
            .axLeaf("Menu.Edit.CheckSpelling")
        }
    }
}

struct PlaybackCommands: View {
    let model: AppModel

    var body: some View {
        @Bindable var settings = model.settings
        let playback = model.keyWindowPlayback
        Button(playback.isPlaying ? "Pause" : "Play") { playback.togglePlayPause() }
            .keyboardShortcut(.space, modifiers: [])
            .disabled(playback.player == nil)
        Button("Skip Back 5 Seconds") { playback.skip(by: PlaybackSkip.back.seconds) }
            .keyboardShortcut(.leftArrow, modifiers: [.command])
            .disabled(playback.player == nil)
        Button("Skip Forward 5 Seconds") { playback.skip(by: PlaybackSkip.forward.seconds) }
            .keyboardShortcut(.rightArrow, modifiers: [.command])
            .disabled(playback.player == nil)
        Divider()
        Picker("Playback Speed", selection: rate) {
            ForEach(PlaybackSpeed.all, id: \.self) { speed in
                Text(verbatim: PlaybackSpeed.label(speed)).tag(speed)
            }
        }
        .disabled(playback.player == nil)
        .axLeaf("Menu.Playback.Speed")
        Button("Faster") { playback.stepRate(faster: true) }
            .keyboardShortcut(">", modifiers: [])
            .disabled(playback.player == nil || PlaybackSpeed.step(from: playback.rate, faster: true) == nil)
            .axLeaf("Menu.Playback.Faster")
        Button("Slower") { playback.stepRate(faster: false) }
            .keyboardShortcut("<", modifiers: [])
            .disabled(playback.player == nil || PlaybackSpeed.step(from: playback.rate, faster: false) == nil)
            .axLeaf("Menu.Playback.Slower")
        Toggle("Skip Silences", isOn: $settings.skipSilences)
            .disabled(playback.player == nil)
            .axLeaf("Menu.Playback.SkipSilences")
        Divider()
        Button("Add Flag") { model.addFlagAtPlayhead() }
            .keyboardShortcut("m", modifiers: [])
            .disabled(
                playback.player == nil || model.keyViewerSession != nil || !model.canAddFlags || !model.mainTranscriptCommandsEnabled
                    || PlaybackKeyMonitor.stageShowsTake(model)
            )
            .axLeaf("Menu.Playback.AddFlag")
        Button("Previous Flag") { model.jumpToFlag(forward: false) }
            .keyboardShortcut(.leftArrow, modifiers: [.command, .option])
            .disabled(playback.player == nil || !model.keyWindowHasFlags)
            .axLeaf("Menu.Playback.PreviousFlag")
        Button("Next Flag") { model.jumpToFlag(forward: true) }
            .keyboardShortcut(.rightArrow, modifiers: [.command, .option])
            .disabled(playback.player == nil || !model.keyWindowHasFlags)
            .axLeaf("Menu.Playback.NextFlag")
        Button("Copy Flags as Timestamps") { model.copyFlagsAsTimestamps() }
            .disabled(!model.keyWindowHasFlags)
            .axLeaf("Menu.Playback.CopyFlagsAsTimestamps")
        Divider()
        readAloudItems
    }

    @ViewBuilder
    private var readAloudItems: some View {
        let transport = model.readingTransport
        Button("Read Aloud") { Task { await model.readAloudFromMenu() } }
            .keyboardShortcut("r", modifiers: [.command, .option])
            .disabled(model.introduction.isPresented || !(model.readAloudMenuStatus?.isEnabled ?? false))
            .help(model.readAloudMenuStatus?.blockedMessage ?? "")
            .axLeaf("Menu.Playback.ReadAloud")
        if transport.toggle == .pause {
            Button("Pause Reading") { Task { await model.pauseReading() } }
                .disabled(!transport.toggleEnabled)
                .help(transport.blockedMessage ?? "")
                .axLeaf("Menu.Playback.PauseReading")
        } else {
            Button("Resume Reading") { Task { await model.resumeReading() } }
                .disabled(!transport.toggleEnabled)
                .help(transport.blockedMessage ?? "")
                .axLeaf("Menu.Playback.PauseReading")
        }
        Button("Previous Sentence") { Task { await model.skipReading(by: -1) } }
            .disabled(!transport.stepEnabled)
            .help(transport.blockedMessage ?? "")
            .axLeaf("Menu.Playback.PreviousSentence")
        Button("Skip Sentence") { Task { await model.skipReading(by: 1) } }
            .disabled(!transport.stepEnabled)
            .help(transport.blockedMessage ?? "")
            .axLeaf("Menu.Playback.SkipSentence")
        Button("Stop Reading") { Task { await model.stopReading() } }
            .disabled(!transport.stopEnabled)
            .axLeaf("Menu.Playback.StopReading")
    }

    private var rate: Binding<Double> {
        Binding(
            get: { model.keyWindowPlayback.rate },
            set: { model.keyWindowPlayback.setRate($0) }
        )
    }
}

struct DictationCommands: View {
    let model: AppModel
    let scratchpad: ScratchpadController

    var body: some View {
        let dictationItem = MenuBarController.dictationMenuItem(for: model.dictationState)
        Button(dictationItem.title) {
            dictationItem.stops ? model.stopDictationFromIntent() : model.startDictationFromIntent()
        }
        .disabled(model.introduction.isPresented)
        Button(scratchpad.isOpen ? "Hide Scratchpad" : "Show Scratchpad") {
            scratchpad.toggle()
        }
        .keyboardShortcut("k", modifiers: [.command, .shift])
        .disabled(model.introduction.isPresented)
    }
}

struct CaptionsCommands: View {
    let model: AppModel
    let liveCaptions: LiveCaptionsController

    var body: some View {
        if model.features.isEnabled(.liveCaptions) {
            Button(liveCaptions.isActive ? "Stop Live Captions" : "Start Live Captions") {
                model.toggleLiveCaptions()
            }
            .keyboardShortcut("l", modifiers: [.command, .shift])
            .disabled(
                !liveCaptions.isActive
                    && (model.introduction.isPresented || model.liveCaptionsUnavailableReason != nil)
            )
            Picker("Listen To", selection: sourceBinding) {
                Text("Microphone").tag("microphone")
                Text("System Audio").tag("systemAudio")
                let choices = model.captionApps.choices(saved: model.settings.liveCaptionsSourceRaw)
                if !choices.isEmpty { Divider() }
                ForEach(choices) { Text(verbatim: $0.title).tag($0.setting) }
            }
            .axLeaf("Menu.Captions.ListenTo")
            Picker("Translate To", selection: translateBinding) {
                CaptionTranslateChoices(model: model)
            }
            .axLeaf("Menu.Captions.TranslateTo")
            Divider()
            Button(liveCaptions.isPresenterOpen ? "Exit Presenter Mode" : "Enter Presenter Mode") {
                liveCaptions.togglePresenter()
            }
            .keyboardShortcut("p", modifiers: [.command, .shift])
            Button("Save Captions…") { Task { await liveCaptions.saveCaptionsHistory(using: model.filePicker) } }
                .disabled(!liveCaptions.hasHistory)
        }
    }

    private var sourceBinding: Binding<String> {
        Binding(
            get: { model.settings.liveCaptionsSourceRaw },
            set: { model.settings.liveCaptionsSourceRaw = $0 }
        )
    }

    private var translateBinding: Binding<String> {
        Binding(
            get: { model.shownLiveCaptionsTranslateTarget },
            set: { raw in Task { await model.chooseLiveCaptionsTranslateTarget(raw) } }
        )
    }
}

struct TranscriptCommands: View {
    let model: AppModel

    private var favoriteSegmentHelp: LocalizedStringKey {
        if model.selectedEntryID == nil { return "Save the transcript to the library first" }
        return model.hasFavoriteTarget ? "" : "Click a segment or play the audio first"
    }

    private var segmentHelp: LocalizedStringKey {
        model.hasCurrentSegment ? "" : "Click a segment or play the audio first"
    }

    private var segmentCommandsDisabled: Bool {
        !model.mainTranscriptCommandsEnabled || !model.hasCurrentSegment
    }

    var body: some View {
        Button("Back") { model.returnToOrigin() }
            .keyboardShortcut("[", modifiers: [.command])
            .disabled(!model.backCommandEnabled)
        Button("Next Segment") { model.stepSegment(forward: true) }
            .keyboardShortcut(.downArrow, modifiers: [.command, .option])
            .disabled(!model.mainTranscriptCommandsEnabled || model.player == nil)
            .axLeaf("Menu.Transcript.NextSegment")
        Button("Previous Segment") { model.stepSegment(forward: false) }
            .keyboardShortcut(.upArrow, modifiers: [.command, .option])
            .disabled(!model.mainTranscriptCommandsEnabled || model.player == nil)
            .axLeaf("Menu.Transcript.PreviousSegment")
        Button("Jump to Next Speaker") { model.jumpToNextSpeaker() }
            .keyboardShortcut("j", modifiers: [.command, .shift])
            .disabled(!model.mainTranscriptCommandsEnabled)
        Button("Jump to Next Unnamed Speaker") { model.peopleController.jumpToNextUnnamedSpeaker() }
            .keyboardShortcut("j", modifiers: [.command, .option])
            .disabled(!model.mainTranscriptCommandsEnabled || model.peopleController.transcriptSpeakers.isEmpty)
            .axLeaf("Menu.Transcript.JumpToNextUnnamedSpeaker")
        Button("Jump to Time…") { model.jumpToTimeRequests &+= 1 }
            .keyboardShortcut("j", modifiers: [.command])
            .disabled(!model.mainTranscriptCommandsEnabled)
            .axLeaf("Menu.Transcript.JumpToTime")
        Button("Show Chapters") { model.revealInInspector(.chapters) }
            .keyboardShortcut("o", modifiers: [.command, .shift])
            .disabled(!model.mainTranscriptCommandsEnabled)
            .axLeaf("Menu.Transcript.ShowChapters")
        Button("Start Chapter at Playhead") { model.startChapterAtPlayhead() }
            .disabled(!model.mainTranscriptCommandsEnabled || model.player == nil)
            .axLeaf("Menu.Transcript.StartChapter")
        Divider()
        Button("Rename…") { model.renameRequests &+= 1 }
            .disabled(!model.canRenameOpenTranscript)
            .axLeaf("Menu.Transcript.Rename")
        if model.calendarMeetings.offersEvent(forEntryFrom: model.selectedEntrySourceLink) {
            Button("Link to Calendar Event…") {
                model.calendarMeetings.askForEvent(of: model.selectedEntryID.flatMap(model.libraryEntry(id:)))
            }
            .disabled(!model.canRenameOpenTranscript)
            .axLeaf("Menu.Transcript.LinkToCalendarEvent")
        }
        TranscribeAgainMenu(model: model)
        CompareWithPreviousMenuItem(model: model)
        Button("Auto-Detect Language") { model.settings.selectedLanguage = nil }
            .keyboardShortcut("d", modifiers: [.command, .shift])
        TranslateMenu(model: model)
        Divider()
        if model.transcriptEditorEnabled {
            Toggle("Edit Transcript", isOn: Binding(get: { model.isEditingTranscriptText }, set: { model.setEditingTranscriptText($0) }))
                .disabled(!model.isEditingTranscriptText && !model.canEditTranscriptText)
                .axLeaf("Menu.Transcript.EditTranscript")
        }
        Button("Edit Segment") { model.editFocusedSegment() }
            .disabled(segmentCommandsDisabled)
            .help(segmentHelp)
            .axLeaf("Menu.Transcript.EditSegment")
        Button("Add Note…") { model.noteFocusedSegment() }
            .disabled(segmentCommandsDisabled || model.selectedEntryID == nil)
            .help(favoriteSegmentHelp)
            .axLeaf("Menu.Transcript.AddNote")
        Button("Favorite Segment") {
            guard let id = model.favoriteTargetSegmentID else { return }
            model.toggleSegmentFavorite(id)
        }
        .keyboardShortcut("d", modifiers: [.command])
        .disabled(!model.mainTranscriptCommandsEnabled || !model.hasFavoriteTarget || model.selectedEntryID == nil)
        .help(favoriteSegmentHelp)
        Button("Split Segment") { model.splitFocusedSegment() }
            .disabled(segmentCommandsDisabled)
            .help(segmentHelp)
            .axLeaf("Menu.Transcript.SplitSegment")
        MergeSegmentMenuItem(model: model, isDisabled: segmentCommandsDisabled, help: segmentHelp)
        Button("Delete Segment") { model.deleteFocusedSegment() }
            .disabled(segmentCommandsDisabled)
            .help(segmentHelp)
            .axLeaf("Menu.Transcript.DeleteSegment")
        Divider()
        Button("Rename Speakers…") { model.showingSpeakersSheet = true }
            .disabled(!model.mainTranscriptCommandsEnabled)
            .axLeaf("Menu.Transcript.RenameSpeakers")
        Button(model.hasDetectedSpeakers ? "Detect Speakers Again…" : "Detect Speakers…") { model.openDetectSpeakersAgain() }
            .disabled(!model.canDetectSpeakersAgain)
            .axLeaf("Menu.Transcript.DetectSpeakersAgain")
        Divider()
        Button("Copy Transcript") { Task { await model.copyTranscript() } }
            .keyboardShortcut("c", modifiers: [.command, .shift])
            .disabled(!model.mainTranscriptCommandsEnabled)
        Button("Copy with Timestamps") { model.copyTranscriptToPasteboard(withTimestamps: true, pasteboard: .general) }
            .keyboardShortcut("c", modifiers: [.command, .option])
            .disabled(!model.mainTranscriptCommandsEnabled)
        Button("Copy Time") { model.copyPlayheadTime() }
            .keyboardShortcut("c", modifiers: [.command, .control])
            .disabled(model.keyWindowPlayback.player == nil)
            .axLeaf("Menu.Transcript.CopyTime")
        Button("Copy as Markdown") { model.copyTranscriptAsFormat(.md) }
            .disabled(!model.mainTranscriptCommandsEnabled)
        Button("Copy as SRT") { model.copyTranscriptAsFormat(.srt) }
            .disabled(!model.mainTranscriptCommandsEnabled)
        Button("Copy Favorites") { model.copyTranscriptToPasteboard(withTimestamps: true, favoritesOnly: true, pasteboard: .general) }
            .disabled(!model.selectedEntryHasFavorites || model.keyWindowIsViewer)
        if model.selectedEntrySourceLink != nil {
            Button("Copy Source Link") {
                if let id = model.selectedEntryID { model.copySourceLink(of: id) }
            }
            .disabled(model.keyWindowIsViewer)
            .axLeaf("Menu.Transcript.CopySourceLink")
        }
        Divider()
        Button("Export…") { model.openExportSheet() }
            .keyboardShortcut("e", modifiers: [.command, .shift])
            .disabled(!model.mainTranscriptCommandsEnabled)
        Menu("Export As") {
            ForEach(Array(model.exportPresets.enumerated()), id: \.element.id) { position, preset in
                Button {
                    model.exportWithPreset(preset.id)
                } label: {
                    ExportPresetChecks.label(preset)
                }
                // ⌘E has always been the one-key export; it follows whichever preset is on top.
                .keyboardShortcut(position == 0 ? KeyboardShortcut("e", modifiers: .command) : nil)
            }
        }
        .disabled(!model.mainTranscriptCommandsEnabled)
        Button("Export Audio…") {
            guard let id = model.selectedEntryID else { return }
            model.exportAudio(of: id)
        }
        .disabled(!model.mainTranscriptCommandsEnabled || !model.selectedEntryHasStoredAudio)
        .axLeaf("Menu.Transcript.ExportAudio")
        Button("Trim Audio…") {
            guard let id = model.selectedEntryID else { return }
            model.openTrimSheet(for: id)
        }
        .disabled(!model.mainTranscriptCommandsEnabled || !model.canTrimSelectedEntryAudio)
        .axLeaf("Menu.Transcript.TrimAudio")
        Button("Delete Audio…") {
            guard let id = model.selectedEntryID else { return }
            model.askToDeleteAudio(of: id)
        }
        .disabled(!model.mainTranscriptCommandsEnabled || !model.canDeleteSelectedEntryAudio)
        .axLeaf("Menu.Transcript.DeleteAudio")
        Button("Export Notes…") { model.exportSegmentNotesAsMarkdown() }
            .disabled(!model.canExportSegmentNotes)
        Button("Burn Subtitles into Video…") { model.burn.requestBurnSubtitles() }
            .disabled(!model.mainTranscriptCommandsEnabled || model.burn.burnIsRunning)
        Divider()
        Button("Share…") { model.shareTranscriptAsTextFile() }
            .disabled(!model.mainTranscriptCommandsEnabled)
        Button("Send via Mail…") { model.shareTranscriptViaMail() }
            .keyboardShortcut("m", modifiers: [.command, .shift])
            .disabled(!model.mainTranscriptCommandsEnabled)
        if model.delivery.destinationsEnabled {
            SendToMenu(model: model, entryID: model.selectedEntryID)
        }
        Button("Print Transcript…") { model.printTranscript() }
            .keyboardShortcut("p", modifiers: [.command])
            .disabled(!model.mainTranscriptCommandsEnabled)
        Divider()
        Button("Open in New Window") {
            guard let id = model.selectedEntryID else { return }
            model.openEntryWindow(id)
        }
        .keyboardShortcut("n", modifiers: [.command, .shift])
        .disabled(model.selectedEntryID == nil || model.keyWindowIsViewer)
        .help(model.selectedEntryID == nil ? "Save the transcript to the library first" : "")
        Button("Open in Main Window") { model.openKeyViewerInMainWindow() }
            .disabled(!model.keyWindowIsViewer)
            .axLeaf("Menu.Transcript.OpenInMainWindow")
    }
}

/// The Window menu's own items; the menu lists every open window, transcript windows included, under them.
struct WindowCommands: View {
    let model: AppModel

    var body: some View {
        Button("Manage People…") { model.peopleController.showingPeopleSheet = true }
        Divider()
        Button("Close All Transcript Windows") { model.closeAllEntryWindows() }
            .disabled(model.openEntryWindowIDs.isEmpty)
            .axLeaf("Menu.Window.CloseAllTranscriptWindows")
    }
}

/// Its own view, so the transcript read that spots the last segment stays out of TranscriptCommands.body.
private struct MergeSegmentMenuItem: View {
    let model: AppModel
    let isDisabled: Bool
    let help: LocalizedStringKey

    var body: some View {
        let _ = BodyProbe.hit("MergeSegmentMenuItem", model)
        Button("Merge with Next Segment") { model.mergeFocusedSegmentWithNext() }
            .disabled(isDisabled || !model.focusedSegmentHasNext)
            .help(help)
            .axLeaf("Menu.Transcript.MergeSegment")
    }
}
