import AppKit
import SwiftUI

/// The floating Live Transcript of a take with live text: shown with the pill's rule while Parola isn't frontmost, or whenever the user opens it, until it is closed or the take ends. Unpinned it is only on a desktop Space, and the pill stands in for it wherever it can't be seen.
@MainActor
final class LiveTranscriptPanel {
    nonisolated static let autosaveName = "LiveTranscript"
    /// `isOnActiveSpace` can trail a Space switch, or a window just ordered in, by a moment.
    private static let spaceSettle: Duration = .milliseconds(300)

    private weak var model: AppModel?
    private let makesPanel: Bool
    private let workspace: NotificationCenter
    private let spaceHolds: (@MainActor () -> Bool)?
    private let deskHolds: (@MainActor () -> Bool)?
    private var panel: FloatingPanel?
    private var sentinel: DesktopSentinel?
    private var closeObserver: (any NSObjectProtocol)?
    private var occlusionObserver: (any NSObjectProtocol)?
    private var namingObserver: (any NSObjectProtocol)?
    private var spaceObserver: (any NSObjectProtocol)?
    private var spaceRecheck: Task<Void, Never>?
    private var appActive = true
    /// Just ordered in, before the window server says where it went: counted as seen, so the pill doesn't blink.
    private var settling = false
    /// The sentinel's answer can trail a Space switch or Parola leaving the front; until it has caught up, it isn't trusted to say desktop.
    private var deskSettled = false
    private(set) var isShown = false
    private(set) var watchesDesktop = false

    /// Without a panel, `spaceHolds` stands in for the window (whether it is on the active Space) and `deskHolds` for the sentinel (whether that Space is a desktop). A test posts Space changes to its own `workspace` centre.
    init(
        makesPanel: Bool = true,
        workspace: NotificationCenter = NSWorkspace.shared.notificationCenter,
        spaceHolds: (@MainActor () -> Bool)? = nil,
        deskHolds: (@MainActor () -> Bool)? = nil
    ) {
        self.makesPanel = makesPanel
        self.workspace = workspace
        self.spaceHolds = spaceHolds
        self.deskHolds = deskHolds
    }

    nonisolated static func shouldShow(
        hasLiveTake: Bool, openedByHand: Bool, appActive: Bool, pillEnabled: Bool, closedBefore: Bool
    ) -> Bool {
        hasLiveTake && (openedByHand || (!appActive && pillEnabled && !closedBefore))
    }

    /// Keep on Top means the same over a full-screen app as anywhere else: only a pinned panel joins a full-screen Space. A non-activating panel that joins all Spaces lands on full-screen ones too, so unpinned it keeps to one.
    nonisolated static func collectionBehavior(pinned: Bool) -> NSWindow.CollectionBehavior {
        pinned ? [.canJoinAllSpaces, .fullScreenAuxiliary] : []
    }

    /// An unpinned panel ordered in over a full-screen app would land on that app's Space, so it waits for a desktop.
    nonisolated static func ordersIn(wanted: Bool, pinned: Bool, onDesktop: Bool) -> Bool {
        wanted && (pinned || onDesktop)
    }

    var watchesSpaces: Bool { spaceObserver != nil }

    func bind(_ model: AppModel, appActive: Bool) {
        self.model = model
        self.appActive = appActive
        model.liveTranscriptOnActiveSpace = { [weak self] in self?.seenIfOpenedHere() ?? true }
        model.liveTranscriptDesktopInFront = { [weak self] in self?.watchesDesktop == true ? self?.onDesktop() : nil }
        observe()
    }

    func appActiveChanged(_ active: Bool) {
        appActive = active
        deskSettled = false
        settle()
        update()
    }

    private func observe() {
        withObservationTracking {
            update()
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in self?.observe() }
        }
    }

    /// All read before the rule combines them, so each stays tracked whichever one decides.
    private func update() {
        guard let model else { return }
        let hasTake = model.liveTranscriptTakeIsOn
        let byHand = model.liveTranscriptOpenedByHand
        let pillEnabled = model.showRecordingPill
        let closedBefore = model.liveTranscriptPanelClosed
        let showsSaved = model.liveTranscriptShowsSaved
        let wanted = Self.shouldShow(
            hasLiveTake: hasTake, openedByHand: byHand, appActive: appActive, pillEnabled: pillEnabled, closedBefore: closedBefore
        ) || showsSaved
        if !hasTake, model.liveTranscriptTakePin != nil { model.liveTranscriptTakePin = nil }
        if !hasTake, byHand { model.liveTranscriptOpenedByHand = false }
        let pinned = model.liveTranscriptPinned
        watchDesktop(hasTake && !pinned)
        watchSpaces(wanted)
        applyPin(pinned)
        if Self.ordersIn(wanted: wanted, pinned: pinned, onDesktop: pinned || onDesktop()) { show(model) } else { hide() }
        refreshSeen()
    }

    /// While a speaker's name is typed the panel holds the keyboard, made key without activating Parola; when the edit ends the keyboard goes back where it was.
    static func takesKeyForNaming(_ panel: FloatingPanel, model: AppModel) -> any NSObjectProtocol {
        let handoff = NamingKeyHandoff(window: panel)
        model.liveNamingKeyHandler = { editing in
            if editing { handoff.take() } else { handoff.giveBack() }
        }
        return NotificationCenter.default.addObserver(
            forName: NSWindow.didResignKeyNotification, object: panel, queue: .main
        ) { [weak model] _ in
            MainActor.assumeIsolated { model?.endLiveNaming() }
        }
    }

    /// Never made key: it comes up beside whatever the user is typing in.
    private func show(_ model: AppModel) {
        guard !isShown else { return }
        isShown = true
        settle()
        guard makesPanel else { return }
        let panel = self.panel ?? makePanel(model)
        self.panel = panel
        panel.show(makingKey: false)
    }

    private func hide() {
        guard isShown else { return }
        isShown = false
        panel?.hide()
    }

    private func applyPin(_ pinned: Bool) {
        guard let panel else { return }
        panel.level = pinned ? .floating : .normal
        let behavior = Self.collectionBehavior(pinned: pinned)
        guard panel.collectionBehavior != behavior else { return }
        panel.collectionBehavior = behavior
        if pinned, isShown {
            panel.orderFrontRegardless()
            settle()
        }
    }

    /// The pill stands in for the panel while the panel can't be seen on the active Space; a panel covered by other windows still counts as seen.
    private func refreshSeen() {
        guard let model else { return }
        let seen = isShown && (settling || isOnActiveSpace())
        if model.liveTranscriptPanelShown != seen { model.liveTranscriptPanelShown = seen }
    }

    private func isOnActiveSpace() -> Bool {
        if let spaceHolds { return spaceHolds() }
        guard let panel else { return false }
        return panel.isVisible && panel.isOnActiveSpace
    }

    private func onDesktop() -> Bool {
        if let deskHolds { return deskHolds() }
        guard deskSettled, let sentinel else { return false }
        return sentinel.window.isOnActiveSpace
    }

    /// Asked when the user opens the panel unpinned: over a full-screen app, or with the panel up on another desktop, it couldn't be seen here.
    private func seenIfOpenedHere() -> Bool {
        guard onDesktop() else { return false }
        return !isShown || isOnActiveSpace()
    }

    /// Only while a take runs with the panel unpinned, on the screen the panel is on or comes up on.
    private func watchDesktop(_ watching: Bool) {
        watchesDesktop = watching
        guard deskHolds == nil else { return }
        guard watching else {
            sentinel?.close()
            sentinel = nil
            return
        }
        let screen = panel?.screen ?? NSScreen.main
        if let sentinel {
            sentinel.place(on: screen)
        } else {
            sentinel = DesktopSentinel(on: screen)
            deskSettled = false
            settle()
        }
    }

    private func watchSpaces(_ watching: Bool) {
        guard watching != watchesSpaces else { return }
        if watching {
            spaceObserver = workspace.addObserver(
                forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.spaceChanged() }
            }
        } else if let spaceObserver {
            workspace.removeObserver(spaceObserver)
            self.spaceObserver = nil
        }
    }

    private func spaceChanged() {
        deskSettled = false
        settle()
        update()
    }

    /// Looks again once the window server has caught up.
    private func settle() {
        settling = isShown
        spaceRecheck?.cancel()
        spaceRecheck = Task { [weak self] in
            try? await Task.sleep(for: Self.spaceSettle)
            guard !Task.isCancelled, let self else { return }
            settling = false
            deskSettled = true
            update()
        }
    }

    private func makePanel(_ model: AppModel) -> FloatingPanel {
        let remembered = UserDefaults.standard.string(forKey: "NSWindow Frame \(Self.autosaveName)") != nil
        let panel = FloatingPanel(
            kind: .utility, contentRect: NSRect(x: 0, y: 0, width: 400, height: 520),
            title: String(localized: "Live Transcript"), autosaveName: Self.autosaveName
        )
        let pinned = model.liveTranscriptPinned
        panel.collectionBehavior = Self.collectionBehavior(pinned: pinned)
        panel.level = pinned ? .floating : .normal
        panel.contentMinSize = NSSize(width: 320, height: 240)
        panel.isOpaque = true
        panel.backgroundColor = NSColor(DS.Palette.surface)
        panel.host(LiveTranscriptPanelView(model: model).environment(model).floatingFace())
        namingObserver = Self.takesKeyForNaming(panel, model: model)
        if !remembered, let screen = NSScreen.main?.visibleFrame {
            let size = panel.frame.size
            panel.setFrameOrigin(NSPoint(x: screen.maxX - size.width - 24, y: screen.midY - size.height / 2))
        }
        closeObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification, object: panel, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.closedByUser() }
        }
        occlusionObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didChangeOcclusionStateNotification, object: panel, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshSeen() }
        }
        return panel
    }

    /// The close button gives the pill back, and the choice is kept for the next take; closing the saved card keeps nothing.
    private func closedByUser() {
        isShown = false
        if model?.liveTranscriptTakeIsOn == true { model?.closeLiveTranscript() }
        if model?.liveTranscriptPanelShown == true { model?.liveTranscriptPanelShown = false }
    }
}

/// A transparent, click-through window a point wide that joins every desktop Space but no full-screen one: whether it is on the active Space says which kind is in front on its display.
@MainActor
private final class DesktopSentinel {
    let window: NSWindow

    init(on screen: NSScreen?) {
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1, height: 1), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.ignoresMouseEvents = true
        window.sharingType = .none
        window.isExcludedFromWindowsMenu = true
        window.collectionBehavior = [.canJoinAllSpaces, .transient, .ignoresCycle]
        place(on: screen)
        window.orderFrontRegardless()
    }

    func place(on screen: NSScreen?) {
        guard let frame = screen?.frame, window.frame.origin != frame.origin else { return }
        window.setFrameOrigin(frame.origin)
    }

    func close() {
        window.orderOut(nil)
    }
}

@MainActor
protocol NamingKeyWindow: AnyObject {
    var isKeyWindow: Bool { get }
    func makeKey()
    func resignKey()
}

extension NSWindow: NamingKeyWindow {}

/// Where the keyboard was when a name edit began: the panel itself, another Parola window, or the app in front.
@MainActor
final class NamingKeyHandoff {
    private weak var window: (any NamingKeyWindow)?
    private let appIsActive: () -> Bool
    private let keyWindow: () -> NSWindow?
    private let frontmost: () -> NSRunningApplication?
    private var wasKey = false
    private var previousWindow: NSWindow?
    private var previousApp: NSRunningApplication?

    init(
        window: any NamingKeyWindow,
        appIsActive: @escaping () -> Bool = { NSApp.isActive },
        keyWindow: @escaping () -> NSWindow? = { NSApp.keyWindow },
        frontmost: @escaping () -> NSRunningApplication? = { NSWorkspace.shared.frontmostApplication }
    ) {
        self.window = window
        self.appIsActive = appIsActive
        self.keyWindow = keyWindow
        self.frontmost = frontmost
    }

    func take() {
        guard let window else { return }
        wasKey = window.isKeyWindow
        guard !wasKey else { return }
        if appIsActive() { previousWindow = keyWindow() } else { previousApp = frontmost() }
        window.makeKey()
    }

    func giveBack() {
        defer {
            previousWindow = nil
            previousApp = nil
        }
        guard let window, !wasKey else { return }
        if window.isKeyWindow { window.resignKey() }
        if let previousWindow, previousWindow !== window {
            previousWindow.makeKey()
        } else if let previousApp, !appIsActive() {
            NSApp.yieldActivation(to: previousApp)
            previousApp.activate()
        }
    }
}
