import SwiftUI
import ParolaCore

struct ContentView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.undoManager) private var windowUndoManager
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pageDrawsItsTop = false
    @State private var comparison = TranscriptComparison()

    var body: some View {
        Group {
            if model.introduction.isPresented {
                IntroductionView()
                    .transition(.opacity)
            } else if model.mode == .test, model.settingsRoutePreview {
                SettingsView()
            } else {
                home
                    .transition(.opacity)
            }
        }
        .modifier(HideToolbarTitleIfAvailable())
        .toolbarBackgroundVisibility(toolbarBackground, for: .windowToolbar)
        .onPreferenceChange(HeaderBandPageKey.self) { pageDrawsItsTop = $0 }
        .animation(.smooth(duration: 0.35), value: model.introduction.isPresented)
        .background(MainWindowReporter(model: model))
        .background(LinkPasteInstaller(model: model))
        .axBranch("App")
    }

    /// A solid band keeps scrolled text from showing behind the toolbar's glass; the Stage and the introduction draw their own top, and so does a page that opted into the header band.
    private var toolbarBackground: Visibility {
        model.introduction.isPresented || model.route == .recording || pageDrawsItsTop ? .hidden : .visible
    }

    private var home: some View {
        NavigationSplitView(columnVisibility: sidebarVisibility) {
            LibrarySidebar()
        } detail: {
            ContentRoutes()
                .scrollEdgeEffectStyle(.hard, for: .top)
                .headerBand()
                .safeAreaInset(edge: .top, spacing: 0) { MeetingPromptBanner() }
                .animation(MeetingPromptBanner.animation(reduceMotion: reduceMotion), value: MeetingPromptBanner.isUp(model))
                .modifier(DropOverlay())
                .toolbar { ContentToolbar() }
                .background(ToolbarFitProbe())
                .background(DetailColumnResizeReporter(model: model))
        }
        .modifier(TakeSidebarRelease())
        .environment(comparison)
        .focusedSceneValue(\.transcriptComparison, comparison)
        .background(ComparisonSelectionWatch(comparison: comparison))
        .contentSheets()
        .librarySelectionAlerts()
        .labelDialogs()
        .background { TranslationHostView() }
        .modifier(SplitDropZone())
        .overlay { QuickSearchOverlay(host: .main) }
        .overlay {
            // The Stage counts in on its own clock; the overlay covers whoever left it during the count.
            if let count = model.recordingCountdown, model.route != .recording {
                CountInOverlay(count: count) { model.cancelRecordingCountdown() }
            }
        }
        .overlay(alignment: .bottom) {
            if model.savingTakesBeforeQuit {
                SavingBeforeQuitNotice()
            }
        }
        .alert(
            model.nonFatalWarningTitleText,
            isPresented: Binding(
                get: { model.nonFatalWarning != nil },
                set: { if !$0 { model.nonFatalWarning = nil } }
            )
        ) {
            Button("OK", role: .cancel) { model.nonFatalWarning = nil }
        } message: {
            if let warning = model.nonFatalWarning { Text(warning) }
        }
        .alert(
            "Add \(model.pendingLargeDrop?.count ?? 0) files?",
            isPresented: Binding(
                get: { model.pendingLargeDrop != nil },
                set: { if !$0 { model.cancelLargeDrop() } }
            )
        ) {
            Button("Cancel", role: .cancel) { model.cancelLargeDrop() }
                .axLeaf("Alert.Button.CancelLargeDrop")
            Button("Add Files") { model.confirmLargeDrop() }
                .axLeaf("Alert.Button.AddLargeDrop")
        } message: {
            Text("They go into the queue and are transcribed one at a time.")
        }
        .alert(
            "Transcribe \(model.pendingSeveralFiles?.files.count ?? 0) files?",
            isPresented: Binding(
                get: { model.pendingSeveralFiles != nil },
                set: { if !$0 { model.cancelSeveralFiles() } }
            )
        ) {
            Button("Add to Queue") { model.answerSeveralFiles(.queue) }
                .keyboardShortcut(.defaultAction)
                .axLeaf("Alert.Button.AddSeveralToQueue")
            Button("Transcribe Now") { model.answerSeveralFiles(.now) }
                .axLeaf("Alert.Button.TranscribeSeveralNow")
            Button("Cancel", role: .cancel) { model.cancelSeveralFiles() }
                .axLeaf("Alert.Button.CancelSeveralFiles")
        } message: {
            Text(verbatim: model.severalFilesMessage)
        }
        .alert(
            model.pendingFolderDelete?.title ?? "",
            isPresented: Binding(
                get: { model.pendingFolderDelete != nil },
                set: { if !$0 { model.cancelFolderDelete() } }
            )
        ) {
            Button("Cancel", role: .cancel) { model.cancelFolderDelete() }
                .axLeaf("Alert.Button.CancelFolderDelete")
            Button("Delete", role: .destructive) { model.confirmFolderDelete() }
                .axLeaf("Alert.Button.DeleteFolder")
        } message: {
            if let pending = model.pendingFolderDelete { Text(pending.message) }
        }
        .alert(
            model.folderAlert?.title ?? "",
            isPresented: Binding(
                get: { model.folderAlert != nil },
                set: { if !$0 { model.folderAlert = nil } }
            )
        ) {
            Button("OK", role: .cancel) { model.folderAlert = nil }
                .axLeaf("Alert.Button.OKFolder")
        } message: {
            if let alert = model.folderAlert { Text(alert.message) }
        }
        .onAppear { model.undoManager = windowUndoManager }
        .onChange(of: windowUndoManager) { _, newValue in model.undoManager = newValue }
    }

    private var sidebarVisibility: Binding<NavigationSplitViewVisibility> {
        Binding(get: { model.mainSidebar.visibility }, set: { model.mainSidebar.userSet($0) })
    }
}

/// What a quit is waiting for, so a window that hasn't closed yet doesn't look stuck.
private struct SavingBeforeQuitNotice: View {
    var body: some View {
        ToastCard(
            status: .running(nil),
            message: Text("Saving to your library before Parola quits…"),
            axPrefix: "SavingBeforeQuit"
        )
        .padding(.bottom, DS.Spacing.large)
        .axBranch("SavingBeforeQuit")
    }
}

private struct CountInOverlay: View {
    let count: Int
    let onCancel: () -> Void
    @ScaledMetric(relativeTo: .largeTitle) private var numeralSize: CGFloat = 140

    var body: some View {
        ZStack {
            Color.black.opacity(0.55).ignoresSafeArea()
            VStack(spacing: 20) {
                Text("\(count)")
                    .font(.system(size: numeralSize, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                    .monospacedDigit()
                    .contentTransition(.numericText(countsDown: true))
                Button("Cancel", action: onCancel)
                    .keyboardShortcut(.escape, modifiers: [])
                    .controlSize(.large)
                    .tint(.white)
                    .axLeaf("CountIn.Button.Cancel")
            }
        }
        .transition(.opacity)
    }
}
