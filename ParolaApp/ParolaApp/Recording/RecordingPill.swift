import AppKit
import SwiftUI

/// The take while Parola is in the background: "● 12:34 ▂▅▇ ■" floating over other apps, dragged wherever the user likes.
@MainActor
final class RecordingPill {
    nonisolated static let originKey = SettingKey.recordingPillOrigin.rawValue

    private weak var model: AppModel?
    private let makesPanel: Bool
    private let appIsActive: @MainActor () -> Bool
    private var panel: FloatingPanel?
    private var moveObserver: (any NSObjectProtocol)?
    private var pointerMonitor: Any?
    private let pointer = PillPointer()
    private var placing = false
    private var failure = OutOfSightFailure()
    private(set) var appActive = true
    private(set) var isShown = false

    /// Without a panel the decision is kept and nothing reaches the screen, as a test wants it. A failure is weighed by `appIsActive`, as the menu bar item and the Dock weigh it, so the three agree.
    init(makesPanel: Bool = true, appIsActive: @escaping @MainActor () -> Bool = { NSApp.isActive }) {
        self.makesPanel = makesPanel
        self.appIsActive = appIsActive
    }

    /// A take that failed, or stopped on its own, while the pill showed it stays, as stopped, until Parola comes to the front. A failure, or a call that ended and counts down to Stop, shows even when the × put the pill away.
    nonisolated static func shouldShow(
        appActive: Bool, takeRunning: Bool, enabled: Bool, failureHeld: Bool = false, hiddenForTake: Bool = false, callEnded: Bool = false
    ) -> Bool {
        !appActive && ((takeRunning && (!hiddenForTake || callEnded)) || failureHeld) && enabled
    }

    /// Where the user left it while that spot is still on a screen; else bottom centre of the main screen, above where the dictation overlay sits.
    nonisolated static func frame(size: NSSize, remembered: NSPoint?, screens: [NSRect], fallback: NSRect) -> NSRect {
        if let remembered {
            let kept = NSRect(origin: remembered, size: size)
            if screens.contains(where: { $0.contains(kept) }) { return kept }
        }
        return NSRect(origin: DictationHUDPlacement.aboveOverlayOrigin(for: size, in: fallback), size: size)
    }

    func bind(_ model: AppModel, appActive: Bool) {
        self.model = model
        self.appActive = appActive
        observe()
    }

    /// Where the pill is while it is up, for an answer's card to stay clear of its Stop.
    var frameOnScreen: NSRect? { isShown ? panel?.frame : nil }

    func appActiveChanged(_ active: Bool) {
        appActive = active
        if active { failure.release() }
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
        let running = model.takeIsRunning
        let enabled = model.settings.showRecordingPill
        let held = failure.holds(model.recording, stoppedOnItsOwn: model.takeStoppedOnItsOwn, appActive: appIsActive())
        let hidden = model.recordingPillHiddenForTake
        let callEnded = model.recording.flatMap { TakeRemote.callEnd(for: $0, in: model) } != nil
        let panelShows = model.liveTranscriptPanelShown
        if !panelShows, Self.shouldShow(
            appActive: appActive, takeRunning: running, enabled: enabled, failureHeld: held, hiddenForTake: hidden, callEnded: callEnded
        ) {
            show(model)
        } else {
            hide()
        }
    }

    private func show(_ model: AppModel) {
        guard !isShown else { return }
        isShown = true
        guard makesPanel else { return }
        let panel = self.panel ?? makePanel(model)
        self.panel = panel
        place(panel)
        panel.show()
        watchPointer(true)
    }

    private func hide() {
        guard isShown else { return }
        isShown = false
        watchPointer(false)
        panel?.hide()
    }

    /// A full-screen Space doesn't tell a background panel the pointer came in, so the moves the app in front gets say it instead. Mouse moves need no Accessibility permission.
    private func watchPointer(_ watching: Bool) {
        if watching, pointerMonitor == nil {
            pointerMonitor = NSEvent.addGlobalMonitorForEvents(matching: .mouseMoved) { [weak self] _ in
                Task { @MainActor [weak self] in self?.pointerMoved() }
            }
        } else if !watching, let pointerMonitor {
            NSEvent.removeMonitor(pointerMonitor)
            self.pointerMonitor = nil
            pointer.inside = false
        }
    }

    private func pointerMoved() {
        guard let panel, isShown else { return }
        let inside = panel.frame.contains(NSEvent.mouseLocation)
        if pointer.inside != inside { pointer.inside = inside }
    }

    private func makePanel(_ model: AppModel) -> FloatingPanel {
        let panel = FloatingPanel(kind: .hud, contentRect: NSRect(x: 0, y: 0, width: 200, height: DS.Floating.capsuleHeight))
        panel.host(
            RecordingPillView(
                model: model,
                onShowParola: { [weak self] in self?.showParola() },
                onStop: { TakeRemote.stopOrCancel(model, cancels: $0) },
                onHide: { model.hideRecordingPillForTake() },
                onSize: { [weak self] in self?.fit($0) },
                pointer: pointer
            )
            .floatingFace(anchor: .leading)
        )
        if let size = panel.contentView?.fittingSize, size.width > 0, size.height > 0 {
            panel.setContentSize(size)
        }
        moveObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didMoveNotification, object: panel, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.remember() }
        }
        return panel
    }

    private func place(_ panel: FloatingPanel) {
        let frame = Self.frame(
            size: panel.frame.size,
            remembered: rememberedOrigin,
            screens: NSScreen.screens.map(\.visibleFrame),
            fallback: NSScreen.main?.visibleFrame ?? .zero
        )
        placing = true
        panel.setFrame(frame, display: true)
        placing = false
    }

    private func fit(_ size: CGSize) {
        guard let panel, size.width > 0, size.height > 0, panel.frame.size != size else { return }
        placing = true
        panel.setContentSize(size)
        placing = false
    }

    private var rememberedOrigin: NSPoint? {
        guard let pair = model?.defaults.array(forKey: Self.originKey) as? [Double], pair.count == 2 else { return nil }
        return NSPoint(x: pair[0], y: pair[1])
    }

    private func remember() {
        guard !placing, let panel, let model else { return }
        model.defaults.set([panel.frame.origin.x, panel.frame.origin.y], for: .recordingPillOrigin)
    }

    private func showParola() {
        guard let model else { return }
        TakeRemote.showParola(model) { model.bringMainWindowForward() }
    }
}

/// The pill as its panel shows it; the face rests while the panel is hidden, as it is while Parola is in front.
struct RecordingPillView: View {
    let model: AppModel
    let onShowParola: () -> Void
    let onStop: (_ cancels: Bool) -> Void
    let onHide: () -> Void
    let onSize: (CGSize) -> Void
    let pointer: PillPointer
    @State private var isOnScreen = true

    var body: some View {
        RecordingPillFace(
            model: model, isOnScreen: isOnScreen, onShowParola: onShowParola, onStop: onStop, onHide: onHide, onSize: onSize,
            pointerInside: pointer.inside
        )
        .background(WindowShownReader { isOnScreen = $0 })
    }
}

/// Whether the pointer is over the pill's panel, as the moves another app gets tell it.
@MainActor
@Observable
final class PillPointer {
    var inside = false
}

/// The pill's face: the take's light and clock, which a click answers with Parola, fourteen bars of level, and a red Stop circle; while the pointer is over the pill Add Marker, Pause and the mic slide in beside it and a × at its corner puts it away for the take.
struct RecordingPillFace: View {
    let model: AppModel
    /// Off while the panel is hidden, so the clock, the light and the meter stop drawing.
    let isOnScreen: Bool
    let onShowParola: () -> Void
    /// Told whether the button read Cancel when it was clicked.
    let onStop: (_ cancels: Bool) -> Void
    var onHide: () -> Void = {}
    let onSize: (CGSize) -> Void
    /// The pointer over the panel by the moves another app gets, for where `.onHover` hears nothing.
    var pointerInside = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var revealsControls = false
    @State private var hiding: Task<Void, Never>?
    @State private var markerPress = MarkerPress()

    /// VoiceOver has no pointer to bring the controls in with, so for it they stay.
    private var showsControls: Bool { revealsControls || model.voiceOverIsRunning }

    var body: some View {
        faces
            .animation(
                reduceMotion ? DS.Motion.crossfade : DS.Motion.floatResize,
                value: model.recording.flatMap { TakeRemote.callEnd(for: $0, in: model) } != nil
            )
            .onChange(of: isOnScreen) { _, shown in
                if !shown { revealsControls = false }
            }
    }

    @ViewBuilder
    private var faces: some View {
        if let take = model.recording {
            let warning = TakeRemote.warning(for: take, in: model)
            if let ending = TakeRemote.ending(of: take, stopReason: model.takeStopReason) {
                chrome(stoppedFace(ending), warned: false)
            } else if let prompt = TakeRemote.callEnd(for: take, in: model) {
                chrome(callEndedFace(prompt), warned: true)
            } else {
                chrome(face(take, warning: warning), warned: warning != nil, hidable: true)
                    .onHover { hoverChanged($0, take: take) }
                    .onChange(of: pointerInside) { _, inside in hoverChanged(inside, take: take) }
            }
        }
    }

    /// A take that failed, or stopped on its own, while Parola was in the background: what happened, and the way back to it.
    private func stoppedFace(_ ending: TakeRemote.Ending) -> some View {
        HStack(spacing: DS.Spacing.regular) {
            HStack(spacing: DS.Spacing.small) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(DS.Color.warningText)
                Text(verbatim: TakeRemote.stoppedTitle())
                    .font(DS.Font.bodyStrong)
                    .foregroundStyle(DS.Color.primaryText)
            }
            .help(ending.reason)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: ending.spoken))
            .axLeaf("Label.Stopped")
            Button("Show Recording", action: onShowParola)
                .buttonStyle(DSPillButtonStyle(kind: .quiet, size: .compact))
                .axLeaf("Button.ShowParola")
        }
    }

    /// The take's call ended: what happened, a way to keep recording, and the Stop circle to finish.
    private func callEndedFace(_ prompt: CallEndPrompt) -> some View {
        HStack(spacing: DS.Spacing.regular) {
            HStack(spacing: DS.Spacing.small) {
                Image(systemName: "phone.down.fill")
                    .foregroundStyle(DS.Color.warningText)
                    .accessibilityHidden(true)
                CallEndedTitle(prompt: prompt)
            }
            .accessibilityElement(children: .combine)
            .axLeaf("Label.CallEnded")
            Button("Keep") { TakeRemote.keepRecording(model) }
                .buttonStyle(DSPillButtonStyle(kind: .quiet, size: .compact))
                .help("Keep Recording")
                .accessibilityLabel(Text("Keep Recording"))
                .axLeaf("Button.KeepRecording")
            Button { TakeRemote.finish(model) } label: { DS.Floating.takeStop }
                .buttonStyle(WashOverButtonStyle(tinted: true))
                .help("Finish recording")
                .accessibilityLabel(Text("Finish Recording"))
                .axLeaf("Button.Finish")
        }
    }

    /// A warning rings the pill in amber, so it reads from across the screen; Increase Contrast outlines it. Every face leaves the same room above and before the capsule, where the × sits, so the capsule doesn't shift as the faces change.
    private func chrome(_ content: some View, warned: Bool, hidable: Bool = false) -> some View {
        content
            .padding(.leading, DS.Spacing.regular)
            .padding(.trailing, Self.controlInset)
            .frame(height: DS.Floating.capsuleHeight)
            .background(Capsule().fill(DS.Floating.pressFloor))
            .glassEffect(.regular, in: Capsule())
            .overlay {
                if warned {
                    Capsule().strokeBorder(DS.Color.warningText, lineWidth: 1.5)
                } else if contrast == .increased {
                    Capsule().strokeBorder(.primary.opacity(0.5), lineWidth: 1)
                }
            }
            .overlay(alignment: .topLeading) {
                if hidable, showsControls {
                    hideCircle
                        .offset(x: -Self.hideOverhang, y: -Self.hideOverhang)
                        .transition(.opacity)
                }
            }
            .padding([.top, .leading], Self.hideOverhang)
            .fixedSize()
            .onGeometryChange(for: CGSize.self) { $0.size } action: { onSize($0) }
            .axBranch("RecordingPill")
            .transition(.opacity)
    }

    /// The circle controls sit this far from the capsule's edge, which makes them concentric with it.
    nonisolated static let controlInset: CGFloat = (DS.Floating.capsuleHeight - DS.Floating.control) / 2
    nonisolated static let hideSide: CGFloat = 16
    /// Puts the ×'s centre on the capsule's curve at its top-leading corner, as on a notification banner.
    nonisolated static let hideOverhang: CGFloat = 3

    private func face(_ take: RecordingSession, warning: TakeRemote.Warning?) -> some View {
        HStack(spacing: 0) {
            PillClock(model: model, take: take, warning: warning, ticks: isOnScreen && take.state == .recording, onShowParola: onShowParola)
                .accessibilityAction(named: Text("Hide Recording Pill"), onHide)
            LiveLevelBars(
                model: model,
                style: .pill,
                ink: DS.Color.primaryText.opacity(0.7),
                follows: isOnScreen && !take.isPaused,
                identifier: "Meter.Level",
                paused: take.isPaused
            )
            .padding(.leading, DS.Spacing.regular - 2)
            let shown = Self.controls(
                revealed: showsControls, capturing: take.isCapturing, liveTranscript: model.liveTranscriptTakeIsOn,
                hasMic: model.takeHasMicrophone, muted: model.takeMicMuted
            )
            HStack(spacing: DS.Spacing.tight) {
                if shown.contains(.expand) {
                    expandCircle
                        .transition(.move(edge: .trailing).combined(with: .opacity))
                }
                if shown.contains(.marker) {
                    markerCircle(take)
                        .transition(.move(edge: .trailing).combined(with: .opacity))
                }
                if shown.contains(.pause) {
                    pauseCircle(take)
                        .transition(.move(edge: .trailing).combined(with: .opacity))
                }
                if shown.contains(.mute) {
                    muteCircle
                        .transition(.move(edge: .trailing).combined(with: .opacity))
                }
                stopCircle(take)
            }
            .padding(.leading, DS.Spacing.regular - 2)
        }
    }

    private var hideCircle: some View {
        Button(action: onHide) {
            Image(systemName: "xmark")
                .font(.system(size: 7, weight: .bold))
                .foregroundStyle(DS.Color.secondaryText)
                .frame(width: Self.hideSide, height: Self.hideSide)
                .background(.regularMaterial, in: Circle())
                .overlay { Circle().strokeBorder(DS.Color.separator, lineWidth: 0.5) }
                .contentShape(Circle())
        }
        .buttonStyle(WashOverButtonStyle(tinted: false))
        .help("Hide the pill for this recording")
        .accessibilityLabel("Hide Recording Pill")
        .axLeaf("Button.HidePill")
    }

    private var expandCircle: some View {
        Button { model.showLiveTranscript() } label: {
            Image(systemName: "arrow.up.left.and.arrow.down.right")
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(DS.Color.primaryText)
                .frame(width: DS.Floating.control, height: DS.Floating.control)
        }
        .buttonStyle(PillCircleStyle())
        .help("Show Live Transcript")
        .accessibilityLabel("Show Live Transcript")
        .axLeaf("Button.ShowLiveTranscript")
    }

    enum Control: Equatable {
        case expand, marker, pause, mute, stop
    }

    /// The circles before Stop: the panel's expand, Add Marker and Pause while the pointer is over the pill, then the mic, which stays, slashed, while it is muted; a take with no microphone has none.
    nonisolated static func controls(revealed: Bool, capturing: Bool, liveTranscript: Bool, hasMic: Bool, muted: Bool) -> [Control] {
        var controls: [Control] = []
        if revealed, liveTranscript { controls.append(.expand) }
        if revealed, capturing { controls += [.marker, .pause] }
        if capturing, hasMic, revealed || muted { controls.append(.mute) }
        return controls + [.stop]
    }

    private func markerCircle(_ take: RecordingSession) -> some View {
        let labels = TakeMarkerMenu.groups(labels: model.offeredMarkerLabels, canMark: take.isCapturing) { [model] label in
            TakeRemote.addMarker(model, label: label)
        }
        return Button { markerPress.release(groups: labels) { TakeRemote.addMarker(model) } } label: {
            Image(systemName: "flag.fill")
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(DS.Color.primaryText)
                .symbolEffect(.bounce.up, value: reduceMotion ? 0 : take.markers.count)
                .frame(width: DS.Floating.control, height: DS.Floating.control)
        }
        .buttonStyle(PillCircleStyle())
        .disabled(!take.isCapturing)
        .help(StageControls.help(for: .mark))
        .accessibilityLabel("Add Marker")
        .axLeaf("Button.Mark")
        .markerLabels(labels, press: markerPress)
    }

    private var muteCircle: some View {
        let muted = model.takeMicMuted
        return Button { TakeRemote.toggleMicMute(model) } label: {
            Image(systemName: muted ? "mic.slash.fill" : "mic.fill")
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(muted ? DS.Color.warningText : DS.Color.primaryText)
                .frame(width: DS.Floating.control, height: DS.Floating.control)
        }
        .buttonStyle(PillCircleStyle())
        .help(TakeRemote.muteTitle(muted: muted))
        .accessibilityLabel(Text(verbatim: TakeRemote.muteTitle(muted: muted)))
        .accessibilityValue(Text(verbatim: TakeRemote.micState(muted: muted)))
        .axLeaf("Button.Mute")
    }

    private func pauseCircle(_ take: RecordingSession) -> some View {
        Button { TakeRemote.togglePause(model) } label: {
            Group {
                if take.isPaused {
                    Image(systemName: "circle.fill")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(DS.Color.recordingFill)
                } else {
                    Image(systemName: "pause.fill")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(DS.Color.primaryText)
                }
            }
            .frame(width: DS.Floating.control, height: DS.Floating.control)
        }
        .buttonStyle(PillCircleStyle())
        .help(StageControls.help(for: take.isPaused ? .resume : .pause))
        .accessibilityLabel(take.isPaused ? "Resume Recording" : "Pause Recording")
        .axLeaf("Button.Pause")
    }

    private func stopCircle(_ take: RecordingSession) -> some View {
        let cancels = take.isArming
        return Button { onStop(cancels) } label: {
            if cancels {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(DS.Color.primaryText)
                    .frame(width: DS.Floating.control, height: DS.Floating.control)
                    .background(Circle().fill(DS.Palette.pillFill))
            } else {
                DS.Floating.takeStop
            }
        }
        .buttonStyle(WashOverButtonStyle(tinted: !cancels))
        .disabled(take.state == .finishing)
        .opacity(take.state == .finishing ? DS.Opacity.disabled : 1)
        .help(cancels ? "Cancel the recording before it starts." : "Stop recording and transcribe.")
        .accessibilityLabel(Text(verbatim: TakeRemote.endTitle(for: take)))
        .axLeaf("Button.Stop")
    }

    /// Pause and the × show while the pointer is over the pill and go `DS.Floating.hoverHide` seconds after it leaves.
    private func hoverChanged(_ inside: Bool, take: RecordingSession) {
        hiding?.cancel()
        if inside {
            reveal(true)
        } else {
            hiding = Task {
                try? await Task.sleep(for: .seconds(DS.Floating.hoverHide))
                guard !Task.isCancelled else { return }
                reveal(false)
            }
        }
    }

    private func reveal(_ shown: Bool) {
        withAnimation(reduceMotion ? nil : DS.Motion.floatResize) { revealsControls = shown }
    }
}

/// A plain 24 pt circle for the pill's controls: no glass on the pill's own glass.
private struct PillCircleStyle: ButtonStyle {
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(Circle().fill(hovering || configuration.isPressed ? DS.Palette.pillFillHover : DS.Palette.pillFill))
            .contentShape(Circle())
            .onHover { hovering = $0 }
    }
}

/// The pill's light and clock, which a click answers with Parola; a view of its own, so only it turns over with the take's seconds. A warning the Stage would show sits after the clock in amber, and is what the pointer and VoiceOver hear about.
private struct PillClock: View {
    let model: AppModel
    let take: RecordingSession
    let warning: TakeRemote.Warning?
    /// Off while the panel is hidden or the take's clock can't move.
    let ticks: Bool
    let onShowParola: () -> Void

    var body: some View {
        let now = model.takeClockNow(following: ticks)
        Button(action: onShowParola) {
            HStack(spacing: DS.Spacing.snug) {
                TakeLight(take: take, pulsesFrom: ticks ? take.clockOrigin : nil)
                Text(verbatim: TakeRemote.clock(for: take, now: now))
                    .font(DS.Font.takeTimerCompact)
                    .foregroundStyle(DS.Color.primaryText)
                if let warning {
                    Image(systemName: warning.symbol)
                        .symbolVariant(.fill)
                        .foregroundStyle(DS.Color.warningText)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.quiet)
        .help(warning.map { Text(verbatim: $0.message) } ?? Text("Show Recording"))
        .accessibilityLabel(Text(verbatim: TakeRemote.spokenStatus(for: take, at: now)))
        .accessibilityValue(Text(verbatim: warning?.message ?? ""))
        .accessibilityHint("Show Recording")
        .axLeaf("Button.ShowParola")
    }
}

/// "Call ended", or "Call ended · 8" while auto-stop counts down; its own view, so only it turns over with the seconds.
private struct CallEndedTitle: View {
    let prompt: CallEndPrompt

    var body: some View {
        if let finish = prompt.finishes {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                title(TakeRemote.secondsLeft(until: finish, at: context.date))
            }
        } else {
            Text("Call ended")
                .font(DS.Font.bodyStrong)
                .foregroundStyle(DS.Color.primaryText)
        }
    }

    private func title(_ seconds: Int) -> some View {
        Text("Call ended · \(seconds)")
            .font(DS.Font.bodyStrong)
            .foregroundStyle(DS.Color.primaryText)
            .monospacedDigit()
    }
}
