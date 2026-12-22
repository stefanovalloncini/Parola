import AppKit
import Foundation
import ParolaCore

/// The transcript a sheet, an alert or an edit was opened on: its entry, or its install while the library has no entry for it.
struct OpenTranscriptID: Equatable {
    let entryID: LibraryEntry.ID?
    let install: Int
}

extension AppModel {

    /// Where the main window stands: closed, out of sight (minimized, or hidden with the app), or on screen.
    enum MainWindowPresence: Equatable {
        case closed
        case hidden
        case onScreen
    }

    /// Unit tests have no window: they count as on screen unless a test says otherwise.
    var mainWindowPresence: MainWindowPresence {
        if let mainWindowPresenceOverride { return mainWindowPresenceOverride }
        guard let mainWindow else { return mode == .test ? .onScreen : .closed }
        return mainWindow.isVisible ? .onScreen : .hidden
    }

    /// Whether an alert the main window raises now is seen: the window is key and on screen.
    var mainWindowIsKey: Bool {
        guard appIsActive(), let mainWindow else { return false }
        return mainWindow.isKeyWindow && mainWindow.isVisible
    }

    /// A take's Stop and Cancel are in the main window: it comes forward, or `open` makes a new one after it closed.
    func showMainWindow(activate: () -> Void = { NSApp.activate(ignoringOtherApps: true) }, orOpen open: () -> Void) {
        activate()
        guard let mainWindow else {
            open()
            return
        }
        if mainWindow.isMiniaturized { mainWindow.deminiaturize(nil) }
        mainWindow.makeKeyAndOrderFront(nil)
    }

    /// The main window from outside any scene, as the menu bar and the recording pill need it: in front, or open again after it closed.
    func bringMainWindowForward(activate: () -> Void = { NSApp.activate(ignoringOtherApps: true) }) {
        showMainWindow(activate: activate) { openMainWindowAction?() }
    }

    /// Hands the scene's `openWindow` to the model, the one thing that can put a window on screen.
    func bindOpenEntryWindow(_ action: @escaping (LibraryEntry.ID) -> Void) {
        openEntryWindowAction = action
    }

    func bindOpenSceneWindow(_ action: @escaping (String) -> Void) {
        openSceneWindowAction = action
    }

    func bindOpenMainWindow(_ action: @escaping () -> Void) {
        openMainWindowAction = action
    }

    /// Before any scene has handed over `openWindow`, a reopen request is what gets SwiftUI to present the main scene; the first scene's opener replaces it.
    func bindMainWindowReopenUntilASceneBinds(_ action: @escaping () -> Void) {
        guard openMainWindowAction == nil else { return }
        openMainWindowAction = action
    }

    /// A relaunch that restores only a viewer, or nothing, gets no main window from SwiftUI; menu bar only launches stay windowless.
    func openMainWindowIfMissingAfterLaunch(
        after delay: Duration = .seconds(1),
        activate: () -> Void = { NSApp.activate(ignoringOtherApps: true) }
    ) async {
        try? await Task.sleep(for: delay)
        guard mainWindow == nil, !isHeadless, settings.appVisibilityMode.launchesWithMainWindow else { return }
        bringMainWindowForward(activate: activate)
    }

    /// The one way a transcript window opens; false when the library has no such entry or no scene can open one.
    @discardableResult
    func openEntryWindow(_ id: LibraryEntry.ID, at target: FindTarget? = nil) -> Bool {
        // The session is made before the window so the document is already loading as it draws — but
        // only once the window is certain, or an unopened window would leave a session nobody closes.
        guard libraryEntry(id: id) != nil, let action = openEntryWindowAction else { return false }
        introduction.defer()
        let session = entryWindows.session(for: id, model: self)
        if let target { session.find.open(at: target) }
        action(id)
        return true
    }

    /// Opening a library row: the main pane, or a window of its own when the setting or Option asks for one.
    @discardableResult
    func openEntryFromLibrary(_ id: LibraryEntry.ID, inNewWindow forced: Bool, at target: FindTarget? = nil) -> Bool {
        if forced || settings.openEntriesInNewWindow {
            return openEntryWindow(id, at: target)
        }
        loadEntry(id, at: target)
        return true
    }

    /// A viewer is read-only: this brings its entry up in the main window, where it can be edited.
    func openInMainWindow(_ id: LibraryEntry.ID, activate: () -> Void = { NSApp.activate(ignoringOtherApps: true) }) {
        bringMainWindowForward(activate: activate)
        guard selectedEntryID != id || transcript == nil || !transcriptIsOnScreen else { return }
        _ = loadEntry(id)
    }

    var openTranscriptID: OpenTranscriptID {
        OpenTranscriptID(entryID: selectedEntryID, install: derivedArtifactsGeneration)
    }

    /// Whether the main window still shows it, a save that has given it an entry since included.
    func isStillOpen(_ opened: OpenTranscriptID) -> Bool {
        opened.entryID.map { $0 == selectedEntryID } ?? (opened.install == derivedArtifactsGeneration)
    }

    /// The entry it is in the library by now; nil for one that left the screen before it was saved.
    func entryID(of opened: OpenTranscriptID) -> LibraryEntry.ID? {
        opened.entryID ?? (isStillOpen(opened) ? selectedEntryID : nil)
    }

    /// What was asked about a transcript leaves with it, so the answer can't land on the next one.
    func closeSheetsOfOpenTranscript() {
        if showingSpeakersSheet { showingSpeakersSheet = false }
        if showingRelabelSheet { closeDetectSpeakersAgain() }
        if showingTranscribeAgainLanguages { showingTranscribeAgainLanguages = false }
        pickedTranscribeAgainLanguage = nil
        if pendingRetranscribe != nil { pendingRetranscribe = nil }
        if exportSheetOpen { exportSheetOpen = false }
        if burn.burnSheetOpen { burn.burnSheetOpen = false }
        if pendingSegmentEditID != nil { pendingSegmentEditID = nil }
    }

    func openKeyViewerInMainWindow() {
        guard let id = keyViewerSession?.entryID else { return }
        openInMainWindow(id)
    }

    func entryWindowSession(for id: LibraryEntry.ID) -> EntryWindowSession {
        entryWindows.session(for: id, model: self)
    }

    func releaseEntryWindow(_ session: EntryWindowSession) {
        guard entryWindows.release(session) else { return }
        keyViewerEntryIDs.remove(session.entryID)
    }

    var openEntryWindowIDs: [LibraryEntry.ID] { entryWindows.openIDs }

    /// Window ▸ Close All Transcript Windows: each transcript in a window of its own closes; the main window stays.
    func closeAllEntryWindows() {
        for id in entryWindows.openIDs {
            entryWindows.existingSession(for: id)?.window?.close()
        }
    }

    /// The segments whose text is selected in the main window's Paragraphs.
    var selectedParagraphSegmentIDs: [TranscriptSegment.ID] {
        (mainWindow?.firstResponder as? TranscriptNSTextView)?.selectedSegmentIDs ?? []
    }

    // MARK: - Which window the commands act on

    /// Keyed by entry, so two windows trading focus can't leave the flag stuck on.
    func entryWindowKeyChanged(_ id: LibraryEntry.ID, isKey: Bool) {
        if isKey {
            keyViewerEntryIDs.insert(id)
        } else {
            keyViewerEntryIDs.remove(id)
        }
    }

    var keyWindowIsViewer: Bool { !keyViewerEntryIDs.isEmpty }

    var keyViewerSession: EntryWindowSession? {
        keyViewerEntryIDs.sorted().lazy.compactMap { self.entryWindows.existingSession(for: $0) }.first
    }

    /// Off while a viewer holds focus or another page covers the transcript, where these would act on something the user can't see.
    var mainTranscriptCommandsEnabled: Bool { transcriptIsOnScreen && !keyWindowIsViewer }

    /// Bigger, Smaller and Actual Size act on a transcript in view: the main window's or a viewer's.
    var transcriptTextSizeCommandsEnabled: Bool { keyWindowIsViewer || transcriptIsOnScreen }

    func changeTranscriptTextSize(by delta: Int) {
        settings.transcriptTextSizeStep = TranscriptTextStep.clamped(settings.transcriptTextSizeStep + delta)
    }

    func resetTranscriptTextSize() {
        settings.transcriptTextSizeStep = 0
    }

    /// Back is the main window's: a viewer has no origin to return to.
    var backCommandEnabled: Bool { canReturnToOrigin && !keyWindowIsViewer }

    /// A file holding only the heading would be no export, so the command waits for a first note.
    var canExportSegmentNotes: Bool { mainTranscriptCommandsEnabled && !(selectedEntryNotes.isEmpty && selectedEntryTakeNotes.isEmpty) }

    /// The main window shows the loaded transcript, with no list, results or other page over it.
    var transcriptIsOnScreen: Bool {
        route == .transcript && hasTranscript && !isBrowsingLibrary
    }

    /// The transcript page is up, or the run that ends on it, so the toolbar carries its controls; a run's wait for their text.
    var transcriptToolbarShows: Bool {
        if runIsOnScreen { return true }
        guard case .ready = transcriptRoutePhase else { return false }
        return transcriptIsOnScreen
    }

    var runIsOnScreen: Bool { route == .transcript && transcriptRoutePhase.isRun }

    /// With no transcript in front, ⌘F goes to the page's search field, as in Finder and Mail.
    var findCommandEnabled: Bool {
        if let session = keyViewerSession { return session.transcript != nil }
        if transcriptIsOnScreen { return true }
        return !introduction.isPresented && route.searchTitle() != nil
    }

    func beginFind() {
        if let session = keyViewerSession {
            session.find.begin()
            return
        }
        guard transcriptIsOnScreen else {
            focusLibrarySearch()
            return
        }
        switch transcriptPaneMode {
        case .chat:
            chatSearchRequests &+= 1
        case .summary, .transcript, .notes:
            setTranscriptPaneMode(.transcript)
            if !find.isOpen { toggleFind() }
            find.begin()
        }
    }

    /// What the transport keys and the Playback menu act on: the key viewer's playback, else the main window's.
    var keyWindowPlayback: TranscriptPlayback { keyViewerSession?.playback ?? playback }

    /// What Find Next and Find Previous act on: the key viewer's Find, else the main window's.
    var keyWindowFind: TranscriptFinder { keyViewerSession?.find ?? find }

    /// Find stays open behind Summary, Chat and Notes, so coming back finds the query where it was.
    var transcriptFindBarShows: Bool { find.isOpen && transcriptPaneMode == .transcript }

    /// The main window's Find as its media bar sees it: only while the bar shows, so the other panes keep a bare scrubber.
    var mediaBarFind: TranscriptFinder? { transcriptFindBarShows ? find : nil }

    var keyWindowFindIsOpen: Bool {
        keyViewerSession == nil ? transcriptFindBarShows : keyWindowFind.isOpen
    }
}
