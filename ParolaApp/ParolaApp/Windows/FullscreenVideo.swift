import AppKit
import SwiftUI
import Observation

/// The window the full-screen video plays in; its own type so the key monitor can tell its keys apart.
final class FullscreenVideoWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

/// The main window's video on a screen of its own, with captions and controls that fade out while it plays.
@MainActor
@Observable
final class FullscreenVideo {
    enum Presentation: Equatable {
        /// A Space of its own, the way the green button does it.
        case fullScreen
        /// A plain window at this frame, for runs that must not take over the screen.
        case window(NSRect)
    }

    private(set) var isShown = false
    let chrome = FullscreenChrome()
    private(set) var badge: VideoBadge?
    @ObservationIgnored var badgeDuration: Duration = .milliseconds(1200)
    @ObservationIgnored private var badgeTask: Task<Void, Never>?
    @ObservationIgnored private(set) var window: FullscreenVideoWindow?
    @ObservationIgnored private var delegate: WindowEvents?
    @ObservationIgnored private weak var model: AppModel?

    /// A unit-test host builds the window but keeps it clear and click-through, and never asks for a Space.
    static let staysClear = TestHostSandbox.isTestHost(ProcessInfo.processInfo.environment)

    func enter(model: AppModel, presentation: Presentation = .fullScreen) {
        guard !isShown else { return }
        self.model = model
        let screen = model.mainWindow?.screen ?? NSScreen.main
        let shown: Presentation = Self.staysClear ? .window(NSRect(x: 0, y: 0, width: 640, height: 360)) : presentation
        let frame: NSRect = switch shown {
        case .fullScreen: screen?.frame ?? NSRect(x: 0, y: 0, width: 1280, height: 720)
        case .window(let rect): rect
        }
        let window = FullscreenVideoWindow(
            contentRect: frame,
            // A titled window is kept on screen by AppKit; a borderless one stays wherever a timed run puts it.
            styleMask: shown == .fullScreen ? [.titled, .closable, .resizable, .fullSizeContentView] : [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.title = TranscriptTitleBlock.parts(of: model.transcriptHeaderTitle).name
        window.backgroundColor = .black
        window.appearance = NSAppearance(named: .darkAqua)
        window.tabbingMode = .disallowed
        window.collectionBehavior = [.fullScreenPrimary]
        for button in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            window.standardWindowButton(button)?.isHidden = true
        }
        window.contentView = NSHostingView(rootView: FullscreenVideoView(video: self).environment(model))
        let events = WindowEvents(
            exitedFullScreen: { [weak window] in window?.close() },
            closing: { [weak self] in self?.finish() },
            undoManager: { [weak model] in model?.undoManager }
        )
        window.delegate = events
        delegate = events
        self.window = window
        isShown = true
        chrome.reset()
        if Self.staysClear {
            window.alphaValue = 0
            window.ignoresMouseEvents = true
            window.orderFront(nil)
            return
        }
        window.makeKeyAndOrderFront(nil)
        if shown == .fullScreen { window.toggleFullScreen(nil) }
    }

    /// Shows `badge` over the video for a moment and says it to VoiceOver; the controls stay as they were. Nothing while not shown.
    func showBadge(_ badge: VideoBadge) {
        guard isShown else { return }
        self.badge = badge
        announce(badge.text())
        badgeTask?.cancel()
        let duration = badgeDuration
        badgeTask = Task { [weak self] in
            try? await Task.sleep(for: duration)
            guard !Task.isCancelled, self?.badge?.id == badge.id else { return }
            self?.badge = nil
        }
    }

    func bringForward() {
        guard let window, !Self.staysClear else { return }
        window.makeKeyAndOrderFront(nil)
    }

    /// Back to the main window where it was; the player keeps its place and whether it was playing.
    func exit() {
        guard let window else { return }
        if window.styleMask.contains(.fullScreen) {
            window.toggleFullScreen(nil)
        } else {
            window.close()
        }
    }

    private func finish() {
        guard isShown else { return }
        isShown = false
        chrome.reset()
        badgeTask?.cancel()
        badge = nil
        NSCursor.setHiddenUntilMouseMoves(false)
        window?.delegate = nil
        window?.contentView = nil
        window = nil
        delegate = nil
        guard let model else { return }
        model.playback.resumeFollowing()
        if !Self.staysClear { model.mainWindow?.makeKeyAndOrderFront(nil) }
    }

    private final class WindowEvents: NSObject, NSWindowDelegate {
        let exitedFullScreen: @MainActor () -> Void
        let closing: @MainActor () -> Void
        let undoManager: @MainActor () -> UndoManager?

        init(
            exitedFullScreen: @escaping @MainActor () -> Void,
            closing: @escaping @MainActor () -> Void,
            undoManager: @escaping @MainActor () -> UndoManager?
        ) {
            self.exitedFullScreen = exitedFullScreen
            self.closing = closing
            self.undoManager = undoManager
        }

        // A flag added here goes on the main window's stack, so Edit ▸ Undo in full screen takes it back.
        func windowWillReturnUndoManager(_ window: NSWindow) -> UndoManager? {
            MainActor.assumeIsolated { undoManager() }
        }

        // Any way out of the Space ends the video's window: Esc, the exit button, the green button or the menu bar's own item.
        func windowDidExitFullScreen(_ notification: Notification) {
            MainActor.assumeIsolated { exitedFullScreen() }
        }

        func windowDidFailToEnterFullScreen(_ window: NSWindow) {
            MainActor.assumeIsolated { exitedFullScreen() }
        }

        func windowWillClose(_ notification: Notification) {
            MainActor.assumeIsolated { closing() }
        }
    }
}

/// Whether the full-screen controls show: on any pointer move or key, then gone after a while of playing untouched.
@MainActor
@Observable
final class FullscreenChrome {
    private(set) var controlsShown = true
    @ObservationIgnored var hideDelay: Duration = .milliseconds(2500)
    @ObservationIgnored var pointerOnControls = false
    @ObservationIgnored var isPlaying: @MainActor () -> Bool = { false }
    @ObservationIgnored private var lastActivity = ContinuousClock.now
    @ObservationIgnored private var hideTask: Task<Void, Never>?
    @ObservationIgnored private var hideGeneration = 0

    func noteActivity() {
        lastActivity = .now
        if !controlsShown { controlsShown = true }
        guard hideTask == nil else { return }
        hideGeneration &+= 1
        let generation = hideGeneration
        hideTask = Task { [weak self] in await self?.hideWhenIdle(generation) }
    }

    var hasHideTimer: Bool { hideTask != nil }

    func reset() {
        hideTask?.cancel()
        hideTask = nil
        hideGeneration &+= 1
        controlsShown = true
    }

    /// Sleeps until the last activity is `hideDelay` old, then hides unless paused or the pointer rests on the controls.
    private func hideWhenIdle(_ generation: Int) async {
        defer { if hideGeneration == generation { hideTask = nil } }
        while !Task.isCancelled {
            let due = lastActivity + hideDelay
            if ContinuousClock.now < due {
                try? await Task.sleep(until: due, clock: .continuous)
                continue
            }
            guard !pointerOnControls, isPlaying() else { return }
            controlsShown = false
            NSCursor.setHiddenUntilMouseMoves(true)
            return
        }
    }
}
