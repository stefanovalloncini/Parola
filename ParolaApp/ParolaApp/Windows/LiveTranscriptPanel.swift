import AppKit
import SwiftUI

/// The floating Live Transcript of a take with live text: shown with the pill's rule while Parola isn't frontmost, or whenever the user opens it, until it is closed or the take ends.
@MainActor
final class LiveTranscriptPanel {
    nonisolated static let autosaveName = "LiveTranscript"

    private weak var model: AppModel?
    private var panel: FloatingPanel?
    private var closeObserver: (any NSObjectProtocol)?
    private var appActive = true
    private(set) var isShown = false

    nonisolated static func shouldShow(
        hasLiveTake: Bool, openedByHand: Bool, appActive: Bool, pillEnabled: Bool, closedBefore: Bool
    ) -> Bool {
        hasLiveTake && (openedByHand || (!appActive && pillEnabled && !closedBefore))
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

    private func update() {
        guard let model else { return }
        let hasTake = model.liveTranscriptTakeIsOn
        let byHand = model.liveTranscriptOpenedByHand
        let wanted = Self.shouldShow(
            hasLiveTake: hasTake, openedByHand: byHand, appActive: appActive, pillEnabled: model.showRecordingPill,
            closedBefore: model.liveTranscriptPanelClosed
        ) || model.liveTranscriptShowsSaved
        applyLevel(keepOnTop: model.liveTranscriptKeepOnTop)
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
