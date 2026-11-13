import AppKit
import SwiftUI

/// The floating Live Transcript of a take with live text: shown with the pill's rule while Parola isn't frontmost, or whenever the user opens it, until it is closed or the take ends. Unpinned it keeps to the desktop Space it came up on, and the pill stands in for it wherever it can't be seen.
@MainActor
final class LiveTranscriptPanel {
    nonisolated static let autosaveName = "LiveTranscript"
    /// `isOnActiveSpace` can trail a Space switch by a moment.
    private static let spaceSettle: Duration = .milliseconds(300)

    private weak var model: AppModel?
    private let makesPanel: Bool
    private let workspace: NotificationCenter
    private let spaceHolds: (@MainActor () -> Bool)?
    private var panel: FloatingPanel?
    private var closeObserver: (any NSObjectProtocol)?
    private var occlusionObserver: (any NSObjectProtocol)?
    private var spaceObserver: (any NSObjectProtocol)?
    private var spaceRecheck: Task<Void, Never>?
    private var appActive = true
    private(set) var isShown = false

    /// Without a panel, `spaceHolds` stands in for the window: whether it is, or would be, on the active Space. A test posts Space changes to its own `workspace` centre.
    init(
        makesPanel: Bool = true,
        workspace: NotificationCenter = NSWorkspace.shared.notificationCenter,
        spaceHolds: (@MainActor () -> Bool)? = nil
    ) {
        self.makesPanel = makesPanel
        self.workspace = workspace
        self.spaceHolds = spaceHolds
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

    var watchesSpaces: Bool { spaceObserver != nil }

    func bind(_ model: AppModel, appActive: Bool) {
        self.model = model
        self.appActive = appActive
        model.liveTranscriptOnActiveSpace = { [weak self] in self?.wouldBeOnActiveSpace() ?? true }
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
        applyPin(model.liveTranscriptPinned)
        if wanted { show(model) } else { hide() }
        refreshSeen()
    }

    /// Never made key: it comes up beside whatever the user is typing in.
    private func show(_ model: AppModel) {
        guard !isShown else { return }
        isShown = true
        watchSpaces(true)
        guard makesPanel else { return }
        let panel = self.panel ?? makePanel(model)
        self.panel = panel
        panel.show(makingKey: false)
    }

    private func hide() {
        guard isShown else { return }
        isShown = false
        watchSpaces(false)
        panel?.hide()
    }

    private func applyPin(_ pinned: Bool) {
        guard let panel else { return }
        panel.level = pinned ? .floating : .normal
        let behavior = Self.collectionBehavior(pinned: pinned)
        guard panel.collectionBehavior != behavior else { return }
        panel.collectionBehavior = behavior
        if pinned, isShown { panel.orderFrontRegardless() }
        spaceChanged()
    }

    /// The pill stands in for the panel while the panel can't be seen on the active Space; a panel covered by other windows still counts as seen.
    private func refreshSeen() {
        guard let model else { return }
        let seen = isShown && isOnActiveSpace()
        if model.liveTranscriptPanelShown != seen { model.liveTranscriptPanelShown = seen }
    }

    private func isOnActiveSpace() -> Bool {
        if let spaceHolds { return spaceHolds() }
        guard let panel else { return false }
        return panel.isVisible && panel.isOnActiveSpace
    }

    /// Asked when the user opens the panel; a panel not made yet is made, ordered out, so the window server can answer.
    private func wouldBeOnActiveSpace() -> Bool {
        if let spaceHolds { return spaceHolds() }
        guard makesPanel, let model else { return true }
        let panel = self.panel ?? makePanel(model)
        self.panel = panel
        return panel.isOnActiveSpace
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
            spaceRecheck?.cancel()
        }
    }

    private func spaceChanged() {
        refreshSeen()
        spaceRecheck?.cancel()
        spaceRecheck = Task { [weak self] in
            try? await Task.sleep(for: Self.spaceSettle)
            guard !Task.isCancelled else { return }
            self?.refreshSeen()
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
        watchSpaces(false)
        if model?.liveTranscriptTakeIsOn == true { model?.closeLiveTranscript() }
        if model?.liveTranscriptPanelShown == true { model?.liveTranscriptPanelShown = false }
    }
}
