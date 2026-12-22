import AppKit
import ParolaCore

/// Where the take shows when the menu bar extra is up: its button and the head of its menu.
@MainActor
protocol TakeMenuHost: AnyObject {
    var hasTake: Bool { get }
    func showTake(face: RecordingStatusItem.Face, items: [NSMenuItem])
    func clearTake()
}

/// The take in the menu bar while it runs, "● 12:34" with its controls in a menu; in the app's own item when the extra is shown, else an item of its own.
@MainActor
final class RecordingStatusItem: NSObject {
    struct Control: Equatable {
        let title: String
        let isEnabled: Bool
        let action: Selector
        /// The label a quick-label item gives its marker; the item sits indented under Add Marker.
        var markerLabel: String?
        /// The inputs a Microphone item lists in its submenu, each moving the take's microphone there.
        var microphones: [TakeMicChoice]?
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
        /// The take's microphone is muted, which the item shows as a slashed mic after the clock.
        var micMuted = false
    }

    private weak var model: AppModel?
    /// The menu bar extra, when it is shown, takes the take in place of an item of its own.
    weak var extra: (any TakeMenuHost)?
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

    nonisolated static func menuTitles(for take: RecordingSession, micMuted: Bool? = nil) -> [String] {
        controls(for: take, micMuted: micMuted).map(\.title)
    }

    /// Pause, Mark, Mute and Discard… need a capture; Stop has nothing left once the take finishes, and reads Cancel Recording while it starts; a failed take only leads back to Parola. A pill put away with its × can be brought back from here. `micMuted` is nil for a take with no microphone, which has no Mute. Each of `markerLabels` adds a marker with that label, listed under Add Marker. `microphones`, nil for a take with no microphone, are the Microphone submenu after Mute, enabled while `canSwitchMic`.
    nonisolated static func controls(
        for take: RecordingSession, micMuted: Bool? = nil, liveTranscriptShown: Bool? = nil, pillHidden: Bool = false,
        markerLabels: [String] = [], microphones: [TakeMicChoice]? = nil, canSwitchMic: Bool = false, bundle: Bundle = .main
    ) -> [Control] {
        let showParola = showParolaControl(bundle: bundle)
        if case .failed = take.state { return [showParola] }
        let canEnd = TakeRemote.canEnd(take)
        let pause = take.isPaused ? String(localized: "Resume", bundle: bundle) : String(localized: "Pause", bundle: bundle)
        var controls = [
            Control(title: TakeRemote.endTitle(for: take, bundle: bundle), isEnabled: canEnd, action: take.isArming ? #selector(cancel) : #selector(stop)),
            Control(title: pause, isEnabled: take.isCapturing, action: #selector(togglePause)),
            Control(title: String(localized: "Add Marker", bundle: bundle), isEnabled: take.isCapturing, action: #selector(addMarker)),
        ]
        controls += markerLabels.map {
            Control(title: $0, isEnabled: take.isCapturing, action: #selector(addLabelledMarker(_:)), markerLabel: $0)
        }
        if let micMuted {
            controls.append(Control(
                title: TakeRemote.muteTitle(muted: micMuted, bundle: bundle), isEnabled: take.isCapturing, action: #selector(toggleMicMute)
            ))
        }
        if let microphones {
            controls.append(Control(
                title: String(localized: "Microphone", bundle: bundle), isEnabled: take.isCapturing && canSwitchMic,
                action: #selector(switchMicrophone(_:)), microphones: microphones
            ))
        }
        controls.append(Control(title: String(localized: "Discard…", bundle: bundle), isEnabled: TakeRemote.canDiscard(take), action: #selector(discard)))
        if let liveTranscriptShown {
            let title = liveTranscriptShown
                ? String(localized: "Hide Live Transcript", bundle: bundle) : String(localized: "Show Live Transcript", bundle: bundle)
            controls.append(Control(title: title, isEnabled: true, action: #selector(toggleLiveTranscript)))
        }
        if take.source == .systemAudio {
            controls.append(Control(
                title: String(localized: "Copy Notice for Participants", bundle: bundle), isEnabled: TakeRemote.offersNotice(take),
                action: #selector(copyParticipantNotice)
            ))
        }
        if pillHidden {
            controls.append(Control(title: String(localized: "Show Recording Pill", bundle: bundle), isEnabled: true, action: #selector(showRecordingPill)))
        }
        return controls + [showParola]
    }

    /// A call that ended puts "Call ended", or the seconds left, then Finish Recording and Keep Recording ahead of the usual controls.
    nonisolated static func callEndControls(bundle: Bundle = .main) -> [Control] {
        [
            Control(title: String(localized: "Finish Recording", bundle: bundle), isEnabled: true, action: #selector(finish)),
            Control(title: String(localized: "Keep Recording", bundle: bundle), isEnabled: true, action: #selector(keepRecording)),
        ]
    }

    nonisolated static func showParolaControl(bundle: Bundle = .main) -> Control {
        Control(title: String(localized: "Show Recording", bundle: bundle), isEnabled: true, action: #selector(showParola))
    }

    // NSFont is immutable and safe to read from any thread; it only lacks the annotation.
    private nonisolated(unsafe) static let menuBarFont = NSFont.menuBarFont(ofSize: 0)
    private nonisolated(unsafe) static let clockFont = NSFont.monospacedDigitSystemFont(ofSize: menuBarFont.pointSize, weight: .regular)

    /// The dot in the take's colour, the clock in digits that hold their width as they turn over, and a slashed mic while it is muted; a failed take shows a warning sign and the word for it.
    static func attributedTitle(clock: String, lamp: TakeRemote.Lamp, callEnded: Bool = false, micMuted: Bool = false) -> NSAttributedString {
        let title = NSMutableAttributedString(attributedString: callEnded ? callEndedGlyph(font: menuBarFont) : glyph(for: lamp, font: menuBarFont))
        title.append(NSAttributedString(string: " " + clock, attributes: [.font: clockFont]))
        if micMuted {
            title.append(NSAttributedString(string: " ", attributes: [.font: clockFont]))
            title.append(mutedGlyph(font: menuBarFont))
        }
        return title
    }

    static func mutedGlyph(font: NSFont) -> NSAttributedString {
        let configuration = NSImage.SymbolConfiguration(pointSize: font.pointSize * 0.8, weight: .semibold)
            .applying(NSImage.SymbolConfiguration(paletteColors: [DS.theme.textSecondary.nsColor]))
        let attachment = NSTextAttachment()
        attachment.image = NSImage(systemSymbolName: "mic.slash.fill", accessibilityDescription: nil)?.withSymbolConfiguration(configuration)
        return NSAttributedString(attachment: attachment)
    }

    /// The sign of a call that ended, in the warning colour, ahead of the clock.
    static func callEndedGlyph(font: NSFont) -> NSAttributedString {
        let configuration = NSImage.SymbolConfiguration(pointSize: font.pointSize * 0.8, weight: .semibold)
            .applying(NSImage.SymbolConfiguration(paletteColors: [DS.theme.warningText.nsColor]))
        let attachment = NSTextAttachment()
        attachment.image = NSImage(systemSymbolName: "phone.down.fill", accessibilityDescription: nil)?.withSymbolConfiguration(configuration)
        return NSAttributedString(attachment: attachment)
    }

    /// A shape as well as a colour where the colour alone would carry the state; the dot is a symbol too, so the item keeps its width and baseline as the state changes.
    static func glyph(for lamp: TakeRemote.Lamp, font: NSFont) -> NSAttributedString {
        let symbol: String
        switch lamp {
        case .recording, .waiting: symbol = "circle.fill"
        case .paused: symbol = TakeLight.pauseSymbol
        case .stopped: symbol = "exclamationmark.triangle.fill"
        }
        let size = lamp == .recording || lamp == .waiting ? font.pointSize * 0.6 : font.pointSize * 0.8
        let configuration = NSImage.SymbolConfiguration(pointSize: size, weight: .semibold)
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
        let enabled = model.settings.showRecordingStatusItem
        let take = model.recording
        let held = failure.holds(take, stoppedOnItsOwn: model.takeStoppedOnItsOwn, appActive: appIsActive())
        let inExtra = extra != nil && model.showMenuBarExtra
        if enabled, let take, take.isRunning || held {
            show(take, now: model.takeClockNow(following: take.state == .recording), inExtra: inExtra)
        } else {
            hide()
        }
    }

    /// A warning the Stage would show is the menu's first line, and VoiceOver hears it after the take's status; a take that ended without a Stop says why there instead.
    nonisolated static func face(
        for take: RecordingSession, now: Date, warning: String? = nil, stopReason: String? = nil,
        callEnd: CallEndPrompt? = nil, micMuted: Bool? = nil, liveTranscriptShown: Bool? = nil, pillHidden: Bool = false,
        markerLabels: [String] = [], microphones: [TakeMicChoice]? = nil, canSwitchMic: Bool = false, bundle: Bundle = .main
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
        let muted = micMuted == true
        let status = muted
            ? TakeRemote.spokenStatus(for: take, at: now, bundle: bundle) + ". " + TakeRemote.micState(muted: true, bundle: bundle)
            : TakeRemote.spokenStatus(for: take, at: now, bundle: bundle)
        if let callEnd {
            let line = TakeRemote.callEndLine(callEnd, at: now, bundle: bundle)
            return Face(
                clock: TakeRemote.clock(for: take, now: now),
                lamp: TakeRemote.lamp(for: take),
                callEnded: true,
                spoken: status + ". " + line,
                controls: callEndControls(bundle: bundle) + controls(
                    for: take, micMuted: micMuted, liveTranscriptShown: liveTranscriptShown, pillHidden: pillHidden,
                    markerLabels: markerLabels, microphones: microphones, canSwitchMic: canSwitchMic, bundle: bundle
                ),
                notice: callEnd.finishes == nil ? String(localized: "Call ended", bundle: bundle) : line,
                micMuted: muted
            )
        }
        return Face(
            clock: TakeRemote.clock(for: take, now: now),
            lamp: TakeRemote.lamp(for: take),
            spoken: warning.map { status + ". " + $0 } ?? status,
            controls: controls(
                for: take, micMuted: micMuted, liveTranscriptShown: liveTranscriptShown, pillHidden: pillHidden,
                markerLabels: markerLabels, microphones: microphones, canSwitchMic: canSwitchMic, bundle: bundle
            ),
            notice: warning,
            micMuted: muted
        )
    }

    private func show(_ take: RecordingSession, now: Date, inExtra: Bool) {
        let warning = model.flatMap { TakeRemote.warning(for: take, in: $0) }
        let callEnd = model.flatMap { TakeRemote.callEnd(for: take, in: $0) }
        let liveTranscriptShown = model?.liveTranscriptTakeIsOn == true ? model?.liveTranscriptPanelShown : nil
        let pillHidden = model.map { $0.settings.showRecordingPill && $0.recordingPillHiddenForTake } ?? false
        let micMuted = model.flatMap { $0.takeHasMicrophone ? $0.takeMicMuted : nil }
        let microphones = model.flatMap {
            $0.takeHasMicrophone
                ? AppModel.takeMicChoices(
                    devices: $0.takeInputDevices, inUse: $0.takeMicDeviceName, savedUID: $0.checkedInputUID(among: $0.takeInputDevices)
                )
                : nil
        }
        let face = Self.face(
            for: take, now: now, warning: warning?.message, stopReason: model?.takeStopReason, callEnd: callEnd, micMuted: micMuted,
            liveTranscriptShown: liveTranscriptShown, pillHidden: pillHidden, markerLabels: model?.offeredMarkerLabels ?? [],
            microphones: microphones, canSwitchMic: model?.takeCanSwitchMicrophone ?? false
        )
        if inExtra {
            if dropOwnItem() { self.face = nil }
            guard face != self.face else { return }
            self.face = face
            extra?.showTake(face: face, items: Self.items(face.controls, notice: face.notice, target: self))
            return
        }
        if extra?.hasTake == true {
            extra?.clearTake()
            self.face = nil
        }
        if item == nil, let statusBar {
            let made = statusBar.statusItem(withLength: NSStatusItem.variableLength)
            made.button?.setAccessibilityIdentifier("MenuBar.Button.Recording")
            item = made
        }
        guard face != self.face else { return }
        if face.controls != self.face?.controls || face.notice == nil || self.face?.notice == nil {
            item?.menu = Self.menu(face.controls, notice: face.notice, target: self)
            item?.menu?.delegate = self
        } else if face.notice != self.face?.notice, let line = item?.menu?.items.first {
            line.title = Self.firstSentence(of: face.notice ?? "")
            line.toolTip = face.notice
        }
        self.face = face
        guard let button = item?.button else { return }
        button.attributedTitle = Self.attributedTitle(clock: face.clock, lamp: face.lamp, callEnded: face.callEnded, micMuted: face.micMuted)
        button.setAccessibilityLabel(face.spoken)
    }

    private func hide() {
        face = nil
        extra?.clearTake()
        dropOwnItem()
    }

    @discardableResult
    private func dropOwnItem() -> Bool {
        guard let item else { return false }
        statusBar?.removeStatusItem(item)
        self.item = nil
        return true
    }

    /// What the menu has to say first, then the take's controls, then Show Parola on its own.
    static func menu(_ controls: [Control], notice: String? = nil, target: AnyObject?) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        for item in items(controls, notice: notice, target: target) {
            menu.addItem(item)
        }
        return menu
    }

    static func items(_ controls: [Control], notice: String? = nil, target: AnyObject?) -> [NSMenuItem] {
        var items: [NSMenuItem] = []
        if let notice {
            let line = NSMenuItem(title: firstSentence(of: notice), action: nil, keyEquivalent: "")
            line.isEnabled = false
            line.toolTip = notice
            items.append(line)
        }
        for control in controls {
            if control.action == #selector(showParola), !items.isEmpty { items.append(.separator()) }
            if let microphones = control.microphones {
                items.append(microphoneItem(control, microphones: microphones, target: target))
                continue
            }
            let item = NSMenuItem(title: control.title, action: control.action, keyEquivalent: "")
            item.target = target
            item.isEnabled = control.isEnabled
            if let label = control.markerLabel {
                item.representedObject = label
                item.indentationLevel = 1
            }
            items.append(item)
        }
        return items
    }

    /// The take's Microphone item: a submenu of its inputs, the one in use checked.
    private static func microphoneItem(_ control: Control, microphones: [TakeMicChoice], target: AnyObject?) -> NSMenuItem {
        let item = NSMenuItem(title: control.title, action: nil, keyEquivalent: "")
        item.identifier = NSUserInterfaceItemIdentifier("MenuBar.TakeMicrophone")
        item.isEnabled = control.isEnabled
        let submenu = NSMenu()
        submenu.autoenablesItems = false
        for choice in microphones {
            let row = NSMenuItem(title: choice.name, action: control.action, keyEquivalent: "")
            row.target = target
            row.representedObject = choice.uid
            row.state = choice.checked ? .on : .off
            row.isEnabled = control.isEnabled
            submenu.addItem(row)
        }
        item.submenu = submenu
        return item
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

    @objc private func addLabelledMarker(_ sender: NSMenuItem) {
        guard let model, let label = sender.representedObject as? String else { return }
        TakeRemote.addMarker(model, label: label)
    }

    @objc private func toggleMicMute() {
        guard let model else { return }
        TakeRemote.toggleMicMute(model)
    }

    @objc private func switchMicrophone(_ sender: NSMenuItem) {
        guard let model, let uid = sender.representedObject as? String, sender.state != .on else { return }
        model.chooseTakeInput(uid, name: sender.title)
    }

    @objc private func discard() {
        guard let model else { return }
        Task { await TakeRemote.discard(model, confirm: { await TakeRemote.askToDiscard(model) }) }
    }

    @objc private func toggleLiveTranscript() {
        model?.toggleLiveTranscript()
    }

    @objc private func copyParticipantNotice() {
        TakeRemote.copyParticipantNotice()
    }

    @objc private func showRecordingPill() {
        model?.showRecordingPillAgain()
    }

    @objc private func showParola() {
        guard let model else { return }
        TakeRemote.showParola(model) { model.bringMainWindowForward() }
    }
}

extension RecordingStatusItem: NSMenuDelegate {
    /// CoreAudio device attach and detach aren't observed, so the Microphone submenu reads the inputs again as the menu opens.
    func menuWillOpen(_ menu: NSMenu) {
        guard let model, model.takeHasMicrophone else { return }
        model.refreshTakeInputDevices()
    }
}
