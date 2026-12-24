import SwiftUI
import ParolaCore

/// Back at the leading edge, then the pane switch, as Finder puts its view switch after Back and Forward.
struct TranscriptLeadingItems: ToolbarContent {
    @Environment(AppModel.self) private var model

    var body: some ToolbarContent {
        let _ = BodyProbe.hit("TranscriptLeadingItems", model)
        ToolbarItem(placement: .navigation) {
            TranscriptBackLink()
        }
        if model.features.isEnabled(.ai) || model.offeredPaneModes.count > 1 {
            ToolbarItem {
                Group {
                    if model.toolbarFit.tier.menuPicker {
                        TranscriptPaneMenu()
                    } else {
                        TranscriptPanePicker(iconOnly: model.toolbarFit.tier.iconPicker)
                    }
                }
                .disabled(model.runIsOnScreen)
            }
        }
    }
}

/// The document's own controls as one glass capsule before Record, the read split leading; a narrow detail column folds them into More, Share after Format and Ask AI.
struct TranscriptActionItems: ToolbarContent {
    @Environment(AppModel.self) private var model

    var body: some ToolbarContent {
        let _ = BodyProbe.hit("TranscriptActionItems", model)
        let fit = model.toolbarFit.tier
        ToolbarItemGroup(placement: .primaryAction) {
            Group {
                if model.readingIsOfShownEntry {
                    NowReadingControl(layout: model.nowReadingLayout)
                } else if !fit.foldsReadAloud {
                    ReadAloudButton(source: model.transcriptPaneMode)
                }
                if model.transcriptEditorEnabled {
                    TranscriptEditToggle()
                }
                if !fit.foldsAskAndFormat {
                    TranscriptFormatMenu()
                    if model.features.isEnabled(.ai) {
                        AskAIMenu()
                    }
                }
                if !fit.foldsShare {
                    TranscriptShareMenu()
                }
                if fit.foldsAskAndFormat {
                    TranscriptMoreMenu(includesShare: fit.foldsShare, includesReadAloud: fit.foldsReadAloud && !model.readingIsOfShownEntry)
                }
            }
            .disabled(model.runIsOnScreen)
        }
    }
}

/// Edit mode on and off: the transcript as one text in place of the paragraphs.
struct TranscriptEditToggle: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Toggle(isOn: Binding(get: { model.isEditingTranscriptText }, set: { model.setEditingTranscriptText($0) })) {
            Label("Edit Transcript", systemImage: "character.cursor.ibeam")
        }
        .toggleStyle(.button)
        .disabled(!model.isEditingTranscriptText && !model.canEditTranscriptText)
        .help(model.transcriptEditLockReason.map { Text($0) } ?? Text("Edit Transcript"))
        .axLeaf("Toolbar.Transcript.Button.EditTranscript")
    }
}

/// Format, Ask AI and, when the window is narrower still, Share, as submenus of one button.
struct TranscriptMoreMenu: View {
    let includesShare: Bool
    var includesReadAloud = false

    @Environment(AppModel.self) private var model
    @State private var userPrompts: [Prompt] = []

    var body: some View {
        ToolbarMenuButton(title: String(localized: "More"), symbol: "ellipsis", leaf: "Toolbar.Menu.More", prepare: loadPrompts) {
            TranscriptMoreItems(includesShare: includesShare, includesReadAloud: includesReadAloud, userPrompts: userPrompts)
        }
        .help("More")
    }

    private func loadPrompts() async {
        model.refreshAIAvailability()
        userPrompts = await model.promptLibrary.userPrompts
    }
}

/// More's items: Read Aloud when it folds in, Format and Ask AI, Share when it folds in, then Move to Folder.
struct TranscriptMoreItems: View {
    let includesShare: Bool
    let includesReadAloud: Bool
    let userPrompts: [Prompt]

    @Environment(AppModel.self) private var model

    var body: some View {
        Group {
            if includesReadAloud {
                ReadAloudMoreItem(source: model.transcriptPaneMode)
            }
            Menu {
                TranscriptFormatItems()
            } label: {
                Label("Format", systemImage: "textformat")
            }
            .disabled(model.transcriptPaneMode != .transcript)
            .axLeaf("Toolbar.Transcript.Menu.Format")
            if model.features.isEnabled(.ai) {
                Menu {
                    AskAIItems(userPrompts: userPrompts)
                } label: {
                    Label("Ask AI", systemImage: "sparkles")
                }
                .modifier(AskAIMenuHelp(
                    isRunning: model.isRunningPrompt,
                    unavailableReason: model.isAIAvailable(for: .prompts) ? nil : model.aiUnavailableReason
                ))
                .axLeaf("Toolbar.Transcript.Menu.AskAI")
            }
            if includesShare {
                Menu {
                    TranscriptShareItems()
                } label: {
                    Label("Share", systemImage: "square.and.arrow.up")
                }
                .disabled(!model.hasTranscript)
                .axLeaf("Toolbar.Transcript.Menu.Share")
            }
            if let entry = model.selectedEntryID.flatMap({ model.libraryEntry(id: $0) }) {
                Menu {
                    EntryFolderMenuItems(model: model, entries: [entry])
                } label: {
                    Label("Move to Folder", systemImage: "folder")
                }
                .axLeaf("Toolbar.Transcript.Menu.MoveToFolder")
            }
        }
        .menuIcons()
    }
}

struct TranscriptPanePicker: View {
    var iconOnly = false

    @Environment(AppModel.self) private var model

    var body: some View {
        let _ = BodyProbe.hit("TranscriptPanePicker", model)
        Picker("View", selection: paneModeBinding) {
            ForEach(model.offeredPaneModes, id: \.self) { mode in
                if iconOnly {
                    Image(systemName: Self.symbol(mode))
                        .accessibilityLabel(Self.label(mode))
                        .help(Self.label(mode))
                        .tag(mode)
                } else {
                    Text(Self.label(mode)).tag(mode)
                }
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .fixedSize()
        .id(iconOnly)
        .help(TranscriptPanePicker.help(model.offeredPaneModes))
        .axLeaf("Toolbar.Transcript.Picker.PaneMode")
    }

    private var paneModeBinding: Binding<AppModel.TranscriptPaneMode> {
        Binding(
            get: { model.transcriptPaneMode },
            set: { model.setTranscriptPaneMode($0) }
        )
    }

    static func help(_ modes: [AppModel.TranscriptPaneMode]) -> LocalizedStringKey {
        modes.contains(.notes) ? "Switch between Transcript, Summary, Chat and Notes" : "Switch between Transcript, Summary and Chat"
    }

    static func symbol(_ mode: AppModel.TranscriptPaneMode) -> String {
        switch mode {
        case .transcript: "doc.text"
        case .summary: DS.Symbol.summary
        case .chat: "bubble.left.and.text.bubble.right"
        case .notes: "note.text"
        }
    }

    static func label(_ mode: AppModel.TranscriptPaneMode) -> String {
        switch mode {
        case .transcript: return String(localized: "Transcript")
        case .summary: return String(localized: "Summary")
        case .chat: return String(localized: "Chat")
        case .notes: return String(localized: "Notes")
        }
    }
}

/// The pane switch as one button showing the current pane, for the narrowest toolbar.
struct TranscriptPaneMenu: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let current = model.transcriptPaneMode
        Menu {
            Picker("View", selection: Binding(get: { model.transcriptPaneMode }, set: { model.setTranscriptPaneMode($0) })) {
                ForEach(model.offeredPaneModes, id: \.self) { mode in
                    Label(TranscriptPanePicker.label(mode), systemImage: TranscriptPanePicker.symbol(mode)).tag(mode)
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
            .menuIcons()
        } label: {
            Label(TranscriptPanePicker.label(current), systemImage: TranscriptPanePicker.symbol(current))
        }
        .help(TranscriptPanePicker.help(model.offeredPaneModes))
        .axLeaf("Toolbar.Transcript.Picker.PaneMode")
    }
}

/// Aa: how the transcript reads. Only the Transcript pane has text to lay out.
struct TranscriptFormatMenu: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        ToolbarMenuButton(title: String(localized: "Format"), symbol: "textformat", leaf: "Toolbar.Transcript.Menu.Format") {
            TranscriptFormatItems()
        }
        .disabled(model.transcriptPaneMode != .transcript)
        .help("Layout and display options")
    }
}

/// The View menu's layout and display items, in its order and with its rules.
struct TranscriptFormatItems: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        @Bindable var settings = model.settings
        Group {
            Picker("Layout", selection: layoutBinding) {
                Text("Paragraphs").tag(TranscriptDisplayMode.transcript)
                Text("Segments").tag(TranscriptDisplayMode.segments)
            }
            .pickerStyle(.inline)
            .axLeaf("Toolbar.Transcript.Picker.Layout")
            Divider()
            Toggle(isOn: model.translationSideBySideChecked) { Label("Show Translations Side by Side", systemImage: "rectangle.split.2x1") }
                .disabled(!model.hasTranslation)
                .axLeaf("Toolbar.Transcript.MenuItem.TranslationSideBySide")
            Picker("Text Size", selection: $settings.transcriptTextSizeStep) {
                Text("Small").tag(TranscriptTextSize.small.step)
                Text("Regular").tag(TranscriptTextSize.regular.step)
                Text("Large").tag(TranscriptTextSize.large.step)
                Text("Extra Large").tag(TranscriptTextSize.extraLarge.step)
            }
            .pickerStyle(.inline)
            .axLeaf("Toolbar.Transcript.Picker.TextSize")
            Toggle(isOn: $settings.showTranscriptTimestamps) { Label("Show Timestamps", systemImage: "clock") }
                .axLeaf("Toolbar.Transcript.MenuItem.ShowTimestamps")
            Toggle(isOn: $settings.showTimestampMilliseconds) { Label("Show Milliseconds", systemImage: "timer") }
                .disabled(!model.settings.showTranscriptTimestamps)
                .axLeaf("Toolbar.Transcript.MenuItem.ShowMilliseconds")
            Toggle(isOn: $model.favoritesOnly) { Label("Show Favorites Only", systemImage: "star") }
                .disabled(!model.favoritesOnly && !model.selectedEntryHasFavorites)
                .axLeaf("Toolbar.Transcript.MenuItem.FavoritesOnly")
            Toggle(isOn: $settings.showSubtitleQC) { Label("Subtitle Warnings", systemImage: "exclamationmark.triangle") }
                .disabled(model.settings.transcriptDisplayMode != .segments)
                .axLeaf("Toolbar.Transcript.MenuItem.SubtitleWarnings")
        }
        .menuIcons()
    }

    private var layoutBinding: Binding<TranscriptDisplayMode> {
        Binding(
            get: { model.settings.transcriptDisplayMode },
            set: { model.showTranscriptLayout($0) }
        )
    }
}

struct TranscriptShareMenu: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        ToolbarMenuButton(title: String(localized: "Share"), symbol: "square.and.arrow.up", leaf: "Toolbar.Transcript.Menu.Share") {
            TranscriptShareItems()
        }
        .disabled(!model.hasTranscript)
        .help("Export and share")
    }
}

/// Share's items: export first, then the copies, then the ways to send it on, as the Transcript menu orders them.
struct TranscriptShareItems: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Group {
            Button { model.openExportSheet() } label: { Label("Export…", systemImage: DS.Symbol.export) }
                .axLeaf("Toolbar.Transcript.MenuItem.Export")
            Menu {
                ForEach(model.exportPresets) { preset in
                    Button { model.exportWithPreset(preset.id) } label: {
                        ExportPresetChecks.label(preset)
                    }
                }
            } label: {
                Label("Export As", systemImage: "doc.badge.ellipsis")
            }
            Button {
                guard let id = model.selectedEntryID else { return }
                model.exportAudio(of: id)
            } label: {
                Label("Export Audio…", systemImage: "waveform")
            }
            .disabled(!model.selectedEntryHasStoredAudio)
            .axLeaf("Toolbar.Transcript.MenuItem.ExportAudio")
            Divider()
            Button { Task { await model.copyTranscript() } } label: { Label("Copy Transcript", systemImage: "doc.on.doc") }
                .axLeaf("Toolbar.Transcript.MenuItem.CopyTranscript")
            Button {
                model.copyTranscriptToPasteboard(withTimestamps: true, pasteboard: .general)
            } label: {
                Label("Copy with Timestamps", systemImage: "clock")
            }
            Divider()
            Button { model.shareTranscriptAsTextFile() } label: { Label("Share…", systemImage: "square.and.arrow.up") }
            Button { model.shareTranscriptViaMail() } label: { Label("Send via Mail…", systemImage: "envelope") }
            if model.delivery.destinationsEnabled {
                SendToMenu(model: model, entryID: model.selectedEntryID, symbol: "paperplane")
            }
            Button { model.printTranscript() } label: { Label("Print Transcript…", systemImage: "printer") }
        }
        .menuIcons()
    }
}

/// The toolbar's twin of View ▸ Show Inspector, so a hidden inspector always has a way back.
struct InspectorToolbarToggle: View {
    @Environment(AppModel.self) private var model
    // The preference lives in defaults; reading it here is what redraws the title when it flips.
    @AppStorage(InspectorVisibility.preferenceKey, store: DefaultsStore.current) private var preference = true
    @AppStorage(InspectorVisibility.forcedAtNarrowWidthKey, store: DefaultsStore.current)
    private var forcedAtNarrowWidth = false
    @AppStorage(QueueInspectorVisibility.preferenceKey, store: DefaultsStore.current) private var queuePane = false

    var body: some View {
        let _ = (preference, forcedAtNarrowWidth, queuePane)
        if let inspector = model.routeInspector {
            let title = InspectorVisibility.commandTitle(showing: inspector.isShown)
            Button(action: inspector.toggle) {
                Label(title, systemImage: "sidebar.trailing")
            }
            .help(title)
            .axLeaf("Toolbar.Transcript.Button.Inspector")
        }
    }
}
