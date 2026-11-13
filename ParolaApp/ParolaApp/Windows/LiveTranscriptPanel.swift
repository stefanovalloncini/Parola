import AppKit
import SwiftUI

/// The floating Live Transcript of a take with live text: shown with the pill's rule while Parola isn't frontmost, or whenever the user opens it, until it is closed or the take ends. Unpinned, it steps aside for the pill while a full-screen app is in front on its screen.
@MainActor
final class LiveTranscriptPanel {
    nonisolated static let autosaveName = "LiveTranscript"
    /// The window list catches up with a Space switch a moment after the notice comes.
    private static let settleDelay: Duration = .milliseconds(500)

    private weak var model: AppModel?
    private var panel: FloatingPanel?
    private var closeObserver: (any NSObjectProtocol)?
    private var frontObservers: [any NSObjectProtocol] = []
    private var frontRecheck: Task<Void, Never>?
    private var appActive = true
    private(set) var isShown = false

    nonisolated static func shouldShow(
        hasLiveTake: Bool, openedByHand: Bool, appActive: Bool, pillEnabled: Bool, closedBefore: Bool
    ) -> Bool {
        hasLiveTake && (openedByHand || (!appActive && pillEnabled && !closedBefore))
    }

    /// Keep on Top means the same over a full-screen app as anywhere else: unpinned, the panel isn't drawn over one.
    nonisolated static func stepsAside(keepOnTop: Bool, overFullScreen: Bool) -> Bool {
        overFullScreen && !keepOnTop
    }

    func bind(_ model: AppModel, appActive: Bool) {
        self.model = model
        self.appActive = appActive
        observe()
    }

    func appActiveChanged(_ active: Bool) {
        appActive = active
        update()
    }

    private func observe() {
        withObservationTracking {
            update()
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in self?.observe() }
        }
    }

    /// All read before the rules combine them, so each stays tracked whichever one decides.
    private func update() {
        guard let model else { return }
        let hasTake = model.liveTranscriptTakeIsOn
        let byHand = model.liveTranscriptOpenedByHand
        let pillEnabled = model.showRecordingPill
        let closedBefore = model.liveTranscriptPanelClosed
        let showsSaved = model.liveTranscriptShowsSaved
        let keepOnTop = model.liveTranscriptKeepOnTop
        watchFront(hasTake)
        let overFullScreen = model.liveTranscriptOverFullScreen
        let wanted = !Self.stepsAside(keepOnTop: keepOnTop, overFullScreen: overFullScreen) && (Self.shouldShow(
            hasLiveTake: hasTake, openedByHand: byHand, appActive: appActive, pillEnabled: pillEnabled, closedBefore: closedBefore
        ) || showsSaved)
        applyLevel(keepOnTop: keepOnTop)
        if !hasTake, byHand { model.liveTranscriptOpenedByHand = false }
        if wanted { show(model) } else { hide() }
        if model.liveTranscriptPanelShown != isShown { model.liveTranscriptPanelShown = isShown }
    }

    private func show(_ model: AppModel) {
        guard !isShown else { return }
        isShown = true
        let panel = self.panel ?? makePanel(model)
        self.panel = panel
        panel.show()
    }

    private func hide() {
        guard isShown else { return }
        isShown = false
        panel?.hide()
    }

    private func applyLevel(keepOnTop: Bool) {
        panel?.level = keepOnTop ? .floating : .normal
    }

    /// Only while a take has live text, so nothing reads the window list between takes.
    private func watchFront(_ watching: Bool) {
        guard watching == frontObservers.isEmpty else { return }
        let center = NSWorkspace.shared.notificationCenter
        if watching {
            let names = [NSWorkspace.activeSpaceDidChangeNotification, NSWorkspace.didActivateApplicationNotification]
            frontObservers = names.map { name in
                center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.frontChanged() }
                }
            }
            checkFront()
        } else {
            frontObservers.forEach(center.removeObserver)
            frontObservers = []
            frontRecheck?.cancel()
            if model?.liveTranscriptOverFullScreen == true { model?.liveTranscriptOverFullScreen = false }
        }
    }

    private func frontChanged() {
        checkFront()
        frontRecheck?.cancel()
        frontRecheck = Task { [weak self] in
            try? await Task.sleep(for: Self.settleDelay)
            guard !Task.isCancelled else { return }
            self?.checkFront()
        }
    }

    private func checkFront() {
        guard let model else { return }
        let over = FrontFullScreen.covers(panel?.frame)
        if model.liveTranscriptOverFullScreen != over { model.liveTranscriptOverFullScreen = over }
    }

    private func makePanel(_ model: AppModel) -> FloatingPanel {
        let remembered = UserDefaults.standard.string(forKey: "NSWindow Frame \(Self.autosaveName)") != nil
        let panel = FloatingPanel(
            kind: .utility, contentRect: NSRect(x: 0, y: 0, width: 400, height: 520),
            title: String(localized: "Live Transcript"), autosaveName: Self.autosaveName
        )
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.contentMinSize = NSSize(width: 320, height: 240)
        panel.isOpaque = true
        panel.backgroundColor = NSColor(DS.Palette.surface)
        panel.host(LiveTranscriptPanelView(model: model).environment(model).floatingFace())
        if !remembered, let screen = NSScreen.main?.visibleFrame {
            let size = panel.frame.size
            panel.setFrameOrigin(NSPoint(x: screen.maxX - size.width - 24, y: screen.midY - size.height / 2))
        }
        closeObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification, object: panel, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.closedByUser() }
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
