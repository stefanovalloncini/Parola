import AppKit
import ParolaCore

/// The take in the menu bar while it runs, "● 12:34" with its controls in a menu; an item of its own, so the app's keeps its place.
@MainActor
final class RecordingStatusItem: NSObject {
    struct Control: Equatable {
        let title: String
        let isEnabled: Bool
        let action: Selector
    }

    /// What the item shows; a test reads it back without a status bar.
    struct Face: Equatable {
        var clock: String
        var lamp: TakeRemote.Lamp
        /// The take's call ended and the menu asks whether to finish.
        var callEnded = false
        var spoken: String
        var controls: [Control]
        /// A first line in the menu that only informs, as a failure's reason.
        var notice: String?
    }

    private weak var model: AppModel?
    private let statusBar: NSStatusBar?
    private let appIsActive: @MainActor () -> Bool
    private var item: NSStatusItem?
    private var failure = OutOfSightFailure()
    private(set) var face: Face?

    /// Without a status bar the face is kept and nothing reaches the menu bar, as a test wants it.
    init(statusBar: NSStatusBar? = .system, appIsActive: @escaping @MainActor () -> Bool = { NSApp.isActive }) {
        self.statusBar = statusBar
        self.appIsActive = appIsActive
    }

    func bind(_ model: AppModel) {
        self.model = model
        observe()
    }

    /// Parola is in front: a failure held out of sight is on its Stage or in a notice now.
    func appBecameActive() {
        failure.release()
        if let model { update(model) }
    }

    nonisolated static func menuTitles(for take: RecordingSession) -> [String] {
        controls(for: take).map(\.title)
    }

    /// Pause, Mark and Discard… need a capture; Stop has nothing left once the take finishes, and reads Cancel Recording while it starts; a failed take only leads back to Parola.
    nonisolated static func controls(for take: RecordingSession, bundle: Bundle = .main) -> [Control] {
        let showParola = showParolaControl(bundle: bundle)
        if case .failed = take.state { return [showParola] }
        let canEnd = TakeRemote.canEnd(take)
        let pause = take.isPaused ? String(localized: "Resume", bundle: bundle) : String(localized: "Pause", bundle: bundle)
        return [
            Control(title: TakeRemote.endTitle(for: take, bundle: bundle), isEnabled: canEnd, action: take.isArming ? #selector(cancel) : #selector(stop)),
            Control(title: pause, isEnabled: take.isCapturing, action: #selector(togglePause)),
            Control(title: String(localized: "Add Marker", bundle: bundle), isEnabled: take.isCapturing, action: #selector(addMarker)),
            Control(title: String(localized: "Discard…", bundle: bundle), isEnabled: TakeRemote.canDiscard(take), action: #selector(discard)),
            showParola,
        ]
    }

    /// A call that ended puts Finish and Keep Recording ahead of the usual controls.
    nonisolated static func callEndControls(bundle: Bundle = .main) -> [Control] {
        [
            Control(title: String(localized: "Finish Recording", bundle: bundle), isEnabled: true, action: #selector(finish)),
            Control(title: String(localized: "Keep Recording", bundle: bundle), isEnabled: true, action: #selector(keepRecording)),
        ]
    }

    nonisolated static func showParolaControl(bundle: Bundle = .main) -> Control {
        Control(title: String(localized: "Show Recording", bundle: bundle), isEnabled: true, action: #selector(showParola))
    }

    private nonisolated(unsafe) static let menuBarFont = NSFont.menuBarFont(ofSize: 0)
    private nonisolated(unsafe) static let clockFont = NSFont.monospacedDigitSystemFont(ofSize: menuBarFont.pointSize, weight: .regular)

    /// The dot in the take's colour, the clock in digits that hold their width as they turn over; a failed take shows a warning sign and the word for it.
    nonisolated static func attributedTitle(clock: String, lamp: TakeRemote.Lamp, callEnded: Bool = false) -> NSAttributedString {
        let title = NSMutableAttributedString(attributedString: callEnded ? callEndedGlyph(font: menuBarFont) : glyph(for: lamp, font: menuBarFont))
        title.append(NSAttributedString(string: " " + clock, attributes: [.font: clockFont]))
        return title
    }

    /// The sign of a call that ended, in the warning colour, ahead of the clock.
    nonisolated static func callEndedGlyph(font: NSFont) -> NSAttributedString {
        let configuration = NSImage.SymbolConfiguration(pointSize: font.pointSize * 0.8, weight: .semibold)
            .applying(NSImage.SymbolConfiguration(paletteColors: [DS.theme.warningText.nsColor]))
        let attachment = NSTextAttachment()
        attachment.image = NSImage(systemSymbolName: "phone.down.fill", accessibilityDescription: nil)?.withSymbolConfiguration(configuration)
        return NSAttributedString(attachment: attachment)
    }

    /// A shape as well as a colour where the colour alone would carry the state.
    nonisolated static func glyph(for lamp: TakeRemote.Lamp, font: NSFont) -> NSAttributedString {
        let symbol: String
        switch lamp {
        case .recording, .waiting:
            return NSAttributedString(string: "●", attributes: [.font: font, .foregroundColor: lamp.tint.nsColor])
        case .paused: symbol = TakeLight.pauseSymbol
        case .stopped: symbol = "exclamationmark.triangle.fill"
        }
        let configuration = NSImage.SymbolConfiguration(pointSize: font.pointSize * 0.8, weight: .semibold)
            .applying(NSImage.SymbolConfiguration(paletteColors: [lamp.tint.nsColor]))
        let attachment = NSTextAttachment()
        attachment.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?.withSymbolConfiguration(configuration)
        return NSAttributedString(attachment: attachment)
    }

    private func observe() {
        guard let model else { return }
        withObservationTracking {
            update(model)
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in self?.observe() }
        }
    }

    /// A failure, or a take that stopped on its own, stays up as stopped when it came while Parola was in the background.
    private func update(_ model: AppModel) {
        let enabled = model.showRecordingStatusItem
        let take = model.recording
        let held = failure.holds(take, stoppedOnItsOwn: model.takeStoppedOnItsOwn, appActive: appIsActive())
        if enabled, let take, take.isRunning || held {
            show(take, now: model.takeClockNow(following: take.state == .recording))
        } else {
            hide()
        }
    }

    /// A warning the Stage would show is the menu's first line, and VoiceOver hears it after the take's status; a take that ended without a Stop says why there instead.
    nonisolated static func face(
        for take: RecordingSession, now: Date, warning: String? = nil, stopReason: String? = nil,
        callEnd: CallEndPrompt? = nil, bundle: Bundle = .main
    ) -> Face {
        if let ending = TakeRemote.ending(of: take, stopReason: stopReason, bundle: bundle) {
            return Face(
                clock: TakeRemote.stoppedTitle(bundle: bundle),
                lamp: .stopped,
                spoken: ending.spoken,
                controls: [showParolaControl(bundle: bundle)],
                notice: ending.reason
            )
        }
        let status = TakeRemote.spokenStatus(for: take, at: now, bundle: bundle)
        if let callEnd {
            let line = TakeRemote.callEndLine(callEnd, at: now, bundle: bundle)
            return Face(
                clock: TakeRemote.clock(for: take, now: now),
                lamp: TakeRemote.lamp(for: take),
                callEnded: true,
                spoken: status + ". " + line,
                controls: callEndControls(bundle: bundle) + controls(for: take, bundle: bundle),
                notice: line
            )
        }
        return Face(
            clock: TakeRemote.clock(for: take, now: now),
            lamp: TakeRemote.lamp(for: take),
            spoken: warning.map { status + ". " + $0 } ?? status,
            controls: controls(for: take, bundle: bundle),
            notice: warning
        )
    }

    private func show(_ take: RecordingSession, now: Date) {
        if item == nil, let statusBar {
            let made = statusBar.statusItem(withLength: NSStatusItem.variableLength)
            made.button?.setAccessibilityIdentifier("MenuBar.Button.Recording")
            item = made
        }
        let warning = model.flatMap { TakeRemote.warning(for: take, in: $0) }
        let callEnd = model.flatMap { TakeRemote.callEnd(for: take, in: $0) }
        let face = Self.face(for: take, now: now, warning: warning?.message, stopReason: model?.takeStopReason, callEnd: callEnd)
        guard face != self.face else { return }
        if face.controls != self.face?.controls || face.notice == nil || self.face?.notice == nil {
            item?.menu = Self.menu(face.controls, notice: face.notice, target: self)
        } else if face.notice != self.face?.notice, let line = item?.menu?.items.first {
            line.title = Self.firstSentence(of: face.notice ?? "")
            line.toolTip = face.notice
        }
        self.face = face
        guard let button = item?.button else { return }
        button.attributedTitle = Self.attributedTitle(clock: face.clock, lamp: face.lamp, callEnded: face.callEnded)
        button.setAccessibilityLabel(face.spoken)
    }

    private func hide() {
        face = nil
        guard let item else { return }
        statusBar?.removeStatusItem(item)
        self.item = nil
    }

    /// What the menu has to say first, then the take's controls, then Show Parola on its own.
    static func menu(_ controls: [Control], notice: String? = nil, target: AnyObject?) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        if let notice {
            let line = NSMenuItem(title: firstSentence(of: notice), action: nil, keyEquivalent: "")
            line.isEnabled = false
            line.toolTip = notice
            menu.addItem(line)
        }
        for control in controls {
            if control.action == #selector(showParola), !menu.items.isEmpty { menu.addItem(.separator()) }
            let item = NSMenuItem(title: control.title, action: control.action, keyEquivalent: "")
            item.target = target
            item.isEnabled = control.isEnabled
            menu.addItem(item)
        }
        return menu
    }

    /// A menu line doesn't wrap, so a long reason shows its first sentence and keeps the rest for the tooltip.
    nonisolated static func firstSentence(of text: String) -> String {
        guard let end = text.range(of: ". ") else { return text }
        return String(text[..<end.lowerBound]) + "."
    }

    @objc private func stop() {
        guard let model else { return }
        TakeRemote.stop(model)
    }

    @objc private func finish() {
        guard let model else { return }
        TakeRemote.finish(model)
    }

    @objc private func keepRecording() {
        guard let model else { return }
        TakeRemote.keepRecording(model)
    }

    @objc private func cancel() {
        guard let model else { return }
        TakeRemote.stopOrCancel(model, cancels: true)
    }

    @objc private func togglePause() {
        guard let model else { return }
        TakeRemote.togglePause(model)
    }

    @objc private func addMarker() {
        guard let model else { return }
        TakeRemote.addMarker(model)
    }

    @objc private func discard() {
        guard let model else { return }
        Task { await TakeRemote.discard(model, confirm: { await TakeRemote.askToDiscard(model) }) }
    }

    @objc private func showParola() {
        guard let model else { return }
        TakeRemote.showParola(model) { model.bringMainWindowForward() }
    }
}
