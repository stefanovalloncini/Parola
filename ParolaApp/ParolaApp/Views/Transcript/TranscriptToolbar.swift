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
        if model.features.isEnabled(.ai) {
            ToolbarItem {
                TranscriptPanePicker(iconOnly: model.toolbarFit.tier.iconPicker)
            }
        }
    }
}

/// The document's own controls, one glass group before Record; a narrow detail column folds them into More.
struct TranscriptActionItems: ToolbarContent {
    @Environment(AppModel.self) private var model

    var body: some ToolbarContent {
        let _ = BodyProbe.hit("TranscriptActionItems", model)
        let fit = model.toolbarFit.tier
        ToolbarItemGroup(placement: .primaryAction) {
            if !fit.foldsFormat {
                TranscriptFormatMenu()
            }
            if model.readingIsOfShownEntry {
                NowReadingControl(layout: model.nowReadingLayout)
            } else {
                ReadAloudButton(source: model.transcriptPaneMode)
            }
            if fit.foldsAskAndShare {
                TranscriptMoreMenu(includesFormat: fit.foldsFormat)
            } else {
                if model.features.isEnabled(.ai) {
                    AskAIMenu()
                }
                TranscriptShareMenu()
            }
        }
    }
}

/// Ask AI, Share and, when the window is narrower still, Format, as submenus of one button.
struct TranscriptMoreMenu: View {
    let includesFormat: Bool

    @Environment(AppModel.self) private var model
    @State private var userPrompts: [Prompt] = []

    var body: some View {
        Menu {
            if includesFormat {
                Menu("Format") {
                    TranscriptFormatItems()
                }
                .disabled(model.transcriptPaneMode != .transcript)
                .axLeaf("Toolbar.Transcript.Menu.Format")
            }
            if model.features.isEnabled(.ai) {
                Menu("Ask AI") {
                    AskAIItems(userPrompts: userPrompts)
                        // The toolbar keeps this view alive, so .task runs once; re-read on every open.
                        .onAppear {
                            Task { userPrompts = await model.promptLibrary.userPrompts }
                            model.refreshAIAvailability()
                        }
                }
                .modifier(AskAIMenuHelp(
                    isRunning: model.isRunningPrompt,
                    unavailableReason: model.isAIAvailable(for: .prompts) ? nil : model.aiUnavailableReason
                ))
                .axLeaf("Toolbar.Transcript.Menu.AskAI")
            }
            Menu("Share") {
                TranscriptShareItems()
            }
            .disabled(!model.hasTranscript)
            .axLeaf("Toolbar.Transcript.Menu.Share")
        } label: {
            Label("More", systemImage: "ellipsis.circle")
        }
        .menuIndicator(.hidden)
        .help("More")
        .axLeaf("Toolbar.Menu.More")
        .task {
            userPrompts = await model.promptLibrary.userPrompts
            model.refreshAIAvailability()
        }
    }
}

struct TranscriptPanePicker: View {
    var iconOnly = false

    @Environment(AppModel.self) private var model

    var body: some View {
        let _ = BodyProbe.hit("TranscriptPanePicker", model)
        Picker("View", selection: paneModeBinding) {
            ForEach(AppModel.TranscriptPaneMode.allCases.filter { model.canShow($0) }, id: \.self) { mode in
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
        .help("Switch between Transcript, Summary and Chat")
        .axLeaf("Toolbar.Transcript.Picker.PaneMode")
    }

    private var paneModeBinding: Binding<AppModel.TranscriptPaneMode> {
        Binding(
            get: { model.transcriptPaneMode },
            set: { model.setTranscriptPaneMode($0) }
        )
    }

    static func symbol(_ mode: AppModel.TranscriptPaneMode) -> String {
        switch mode {
        case .transcript: "doc.text"
        case .summary: "sparkles"
        case .chat: "bubble.left.and.text.bubble.right"
        }
    }

    static func label(_ mode: AppModel.TranscriptPaneMode) -> String {
        switch mode {
        case .transcript: return String(localized: "Transcript")
        case .summary: return String(localized: "Summary")
        case .chat: return String(localized: "Chat")
        }
    }
}

/// Aa: how the transcript reads. Only the Transcript pane has text to lay out.
struct TranscriptFormatMenu: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Menu {
            TranscriptFormatItems()
        } label: {
            Label("Format", systemImage: "textformat")
        }
        .menuIndicator(.hidden)
        .disabled(model.transcriptPaneMode != .transcript)
        .help("Layout and display options")
        .axLeaf("Toolbar.Transcript.Menu.Format")
    }
}

/// The View menu's layout and display items, in its order and with its rules.
struct TranscriptFormatItems: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        Picker("Layout", selection: layoutBinding) {
            Text("Paragraphs").tag(TranscriptDisplayMode.transcript)
            Text("Segments").tag(TranscriptDisplayMode.segments)
        }
        .pickerStyle(.inline)
        .axLeaf("Toolbar.Transcript.Picker.Layout")
        Divider()
        Toggle("Show Translations Side by Side", isOn: $model.translationSideBySide)
            .disabled(!model.hasTranslation)
            .axLeaf("Toolbar.Transcript.MenuItem.TranslationSideBySide")
        Toggle("Compact Text", isOn: $model.transcriptCompact)
            .disabled(!model.compactTextApplies)
            .axLeaf("Toolbar.Transcript.MenuItem.CompactText")
        Toggle("Show Favorites Only", isOn: $model.favoritesOnly)
            .disabled(!model.favoritesOnly && !model.selectedEntryHasFavorites)
            .axLeaf("Toolbar.Transcript.MenuItem.FavoritesOnly")
        Toggle("Subtitle Warnings", isOn: $model.showSubtitleQC)
            .disabled(model.transcriptDisplayMode != .segments)
            .axLeaf("Toolbar.Transcript.MenuItem.SubtitleWarnings")
    }

    private var layoutBinding: Binding<TranscriptDisplayMode> {
        Binding(
            get: { model.transcriptDisplayMode },
            set: { model.showTranscriptLayout($0) }
        )
    }
}

struct TranscriptShareMenu: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Menu {
            TranscriptShareItems()
        } label: {
            Label("Share", systemImage: "square.and.arrow.up")
        }
        .menuIndicator(.hidden)
        .disabled(!model.hasTranscript)
        .help("Export and share")
        .axLeaf("Toolbar.Transcript.Menu.Share")
    }
}

/// Share's items: export first, then the copies, then the ways to send it on.
struct TranscriptShareItems: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Button("Export…") { model.openExportSheet() }
            .axLeaf("Toolbar.Transcript.MenuItem.Export")
        Menu("Export As") {
            ForEach(model.exportPresets) { preset in
                Button { model.exportWithPreset(preset.id) } label: {
                    ExportPresetChecks.label(preset)
                }
            }
        }
        Divider()
        Button("Copy Transcript") { Task { await model.copyTranscript() } }
            .axLeaf("Toolbar.Transcript.MenuItem.CopyTranscript")
        Button("Copy with Timestamps") {
            model.copyTranscriptToPasteboard(withTimestamps: true, pasteboard: .general)
        }
        Divider()
        Button("Share…") { model.shareTranscriptAsTextFile() }
        Button("Send via Mail…") { model.shareTranscriptViaMail() }
        Button("Print Transcript…") { model.printTranscript() }
    }
}

/// The toolbar's twin of View ▸ Show Inspector, so a hidden inspector always has a way back.
struct InspectorToolbarToggle: View {
    @Environment(AppModel.self) private var model
    @AppStorage(InspectorVisibility.preferenceKey, store: DefaultsStore.current) private var preference = true
    @AppStorage(InspectorVisibility.forcedAtNarrowWidthKey, store: DefaultsStore.current)
    private var forcedAtNarrowWidth = false

    var body: some View {
        let title = InspectorVisibility.commandTitle(
            showing: InspectorVisibility.isVisible(
                preference: preference, forcedAtNarrowWidth: forcedAtNarrowWidth, isNarrow: model.transcriptPaneIsNarrow
            )
        )
        Button {
            InspectorVisibility.toggle(in: DefaultsStore.current, isNarrow: model.transcriptPaneIsNarrow)
        } label: {
            Label(title, systemImage: "sidebar.trailing")
        }
        .help(title)
        .axLeaf("Toolbar.Transcript.Button.Inspector")
    }
}
