import SwiftUI

/// The floating Liquid Glass controls, bottom centre.
struct StageControls: View {
    let take: RecordingSession
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var glass
    @State private var discarding: Int?
    @State private var holdsPill = false
    @State private var markerPress = MarkerPress()
    @AppStorage(StageNotes.shownKey, store: DefaultsStore.current) private var notesShown = false

    nonisolated static let buttonHeight: CGFloat = 44
    nonisolated static let bottomInset: CGFloat = 24
    /// The bar, its inset from the window edge and 24 pt of air above it, which the text column never enters.
    nonisolated static let reservedHeight: CGFloat = buttonHeight + bottomInset + DS.Spacing.large
    nonisolated static let stopWidth: CGFloat = 96

    /// Which controls a Stage state gets: the bar until Stop, the call-ended question in its place, one pill while the take winds down, one button while its page waits for the notepad, none once it is over.
    enum Layout: Equatable {
        case bar
        case callEnded
        case finishing
        case stopTranscribing
        case open
        case none
    }

    nonisolated static func layout(for mode: StageMode, callEnded: Bool = false) -> Layout {
        switch mode {
        case .live, .paused: callEnded ? .callEnded : .bar
        case .countIn, .preparing, .starting: .bar
        case .finishing: .finishing
        case .transcribing: .stopTranscribing
        case .landed: .open
        case .landing, .failed: .none
        }
    }

    enum Control {
        case pause, mute, mark, notes, stop, cancel, discard, finishing, stopTranscribing, finish, callNote, keepRecording, open
    }

    /// The bar's controls with a key of their own; their help names it, as a menu shows it beside the command.
    enum KeyedControl {
        case pause, resume, mark, stop, cancel
    }

    nonisolated static func help(for control: KeyedControl, bundle: Bundle = .main) -> String {
        let space = String(localized: "Space", bundle: bundle)
        switch control {
        case .pause: return withKey(String(localized: "Pause Recording", bundle: bundle), space)
        case .resume: return withKey(String(localized: "Resume Recording", bundle: bundle), space)
        case .mark: return withKey(String(localized: "Add Marker", bundle: bundle), "⌘B")
        case .stop: return withKey(String(localized: "Stop recording and transcribe", bundle: bundle), "⌘↩")
        case .cancel: return withKey(String(localized: "Cancel the recording before it starts", bundle: bundle), "Esc")
        }
    }

    private nonisolated static func withKey(_ text: String, _ key: String) -> String {
        text + " (" + key + ")"
    }

    /// The glass each control morphs from: whatever ends the take sits in Stop's capsule, so Stop becomes Finish, or the Finishing pill and then Stop Transcribing and Open.
    enum GlassShape: Hashable, Sendable {
        case pause, mute, mark, notes, end, discard, note, keep
    }

    /// Under Reduce Motion no glass carries an identity, so nothing morphs and the controls only crossfade.
    nonisolated static func glassShape(_ control: Control, reduceMotion: Bool) -> GlassShape? {
        guard !reduceMotion else { return nil }
        switch control {
        case .pause: return .pause
        case .mute: return .mute
        case .mark: return .mark
        case .notes: return .notes
        case .discard: return .discard
        case .callNote: return .note
        case .keepRecording: return .keep
        case .stop, .cancel, .finishing, .stopTranscribing, .finish, .open: return .end
        }
    }

    static func layoutChange(reduceMotion: Bool) -> Animation {
        reduceMotion ? DS.Motion.crossfade : DS.Motion.controlsMorph
    }

    /// A file take can pass through finishing in a moment; its pill stays this long, so the bar's fold plays out before Stop Transcribing takes its place.
    nonisolated static let pillHold: Duration = .milliseconds(600)

    nonisolated static func shownLayout(_ layout: Layout, holdingPill: Bool) -> Layout {
        layout == .stopTranscribing && holdingPill ? .finishing : layout
    }

    var body: some View {
        let prompt = TakeRemote.callEnd(for: take, in: model)
        let layout = Self.layout(for: take.mode, callEnded: prompt != nil)
        let shown = Self.shownLayout(layout, holdingPill: holdsPill)
        GlassEffectContainer(spacing: DS.Spacing.small) {
            switch shown {
            case .bar: bar
            case .callEnded:
                if let prompt { callEndedBar(prompt) }
            case .finishing, .stopTranscribing: windingDown(shown)
            case .open: openButton
            case .none: EmptyView()
            }
        }
        .animation(Self.layoutChange(reduceMotion: reduceMotion), value: shown)
        .onChange(of: layout) { old, new in
            if old == .bar || old == .callEnded, new == .finishing || new == .stopTranscribing { holdsPill = true }
        }
        .task(id: holdsPill) {
            guard holdsPill else { return }
            try? await Task.sleep(for: Self.pillHold, clock: model.clock)
            holdsPill = false
        }
        .alert("Discard this recording?", isPresented: confirmingDiscard, presenting: discarding) { takeID in
            // Return keeps the take: only a deliberate click deletes it.
            Button("Cancel", role: .cancel) {}
                .keyboardShortcut(.defaultAction)
                .axLeaf("Stage.Button.KeepRecording")
            Button("Discard", role: .destructive) {
                Task { await Self.discard(takeID, model: model) }
            }
            .axLeaf("Stage.Button.ConfirmDiscard")
        } message: { _ in
            Text("The audio and any notes are deleted.")
        }
    }

    /// One place for both, so the pill turning into Stop Transcribing never cuts the bar's fold short.
    @ViewBuilder
    private func windingDown(_ shown: Layout) -> some View {
        if shown == .finishing {
            finishingPill
        } else {
            stopTranscribingButton
        }
    }

    /// A word in the controls' place, not a control: there is nothing to press while the take winds down.
    private var finishingPill: some View {
        HStack(spacing: DS.Spacing.small) {
            DSSpinner()
            Text("Finishing…")
        }
        .font(DS.Font.bodyStrong)
        .foregroundStyle(DS.Color.secondaryText)
        .padding(.horizontal, DS.Spacing.medium)
        .frame(minWidth: Self.stopWidth, minHeight: Self.buttonHeight, maxHeight: Self.buttonHeight)
        .glassEffect(.regular, in: Capsule())
        .morphs(as: .finishing, in: glass, reduceMotion: reduceMotion)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Finishing the recording")
        .axLeaf("Stage.Label.Finishing")
    }

    /// The take's audio is in the library either way; this only stops the words.
    private var stopTranscribingButton: some View {
        Button {
            model.stopTranscribingTake()
        } label: {
            Label("Stop Transcribing", systemImage: "stop.fill")
                .labelStyle(.titleAndIcon)
                .font(DS.Font.bodyStrong)
        }
        .buttonStyle(GlassCapsuleButtonStyle(height: Self.buttonHeight, horizontalPadding: DS.Spacing.medium, minWidth: Self.stopWidth))
        .help("The recording stays in your library.")
        .accessibilityLabel("Stop Transcribing")
        .axLeaf("Stage.Button.StopTranscribing")
        .morphs(as: .stopTranscribing, in: glass, reduceMotion: reduceMotion)
    }

    private var openButton: some View {
        Button(StageLandedLine.hasTranscript(take, model: model) ? "Open Transcript" : "Open Recording") {
            model.openWaitingTake(take.takeID)
        }
        .font(DS.Font.bodyStrong)
        .buttonStyle(GlassCapsuleButtonStyle(height: Self.buttonHeight, horizontalPadding: DS.Spacing.medium, minWidth: Self.stopWidth))
        .axLeaf("Stage.Button.Open")
        .morphs(as: .open, in: glass, reduceMotion: reduceMotion)
    }

    /// A narrow Stage keeps every control and draws Notes as its sign alone.
    private var bar: some View {
        ViewThatFits(in: .horizontal) {
            barControls(namesNotes: true)
            barControls(namesNotes: false)
        }
    }

    private func barControls(namesNotes: Bool) -> some View {
        HStack(spacing: DS.Spacing.regular) {
            if take.isArming {
                cancelButton
            } else {
                pauseButton
                if model.takeHasMicrophone { muteButton }
                markButton
                notesButton(named: namesNotes)
                stopButton
                discardButton
            }
        }
        .labelStyle(.titleAndIcon)
        .font(DS.Font.bodyStrong)
        .animation(Self.layoutChange(reduceMotion: reduceMotion), value: take.isArming)
    }

    /// Pause, Mark and Discard… fold away; Stop becomes Finish, beside the question and Keep Recording. A narrow Stage keeps the question's sign and drops its words.
    private func callEndedBar(_ prompt: CallEndPrompt) -> some View {
        ViewThatFits(in: .horizontal) {
            callEndedControls(prompt, showsQuestion: true)
            callEndedControls(prompt, showsQuestion: false)
        }
    }

    private func callEndedControls(_ prompt: CallEndPrompt, showsQuestion: Bool) -> some View {
        HStack(spacing: DS.Spacing.regular) {
            callEndedNote(showsQuestion: showsQuestion)
            keepRecordingButton
            finishButton(prompt)
        }
        .labelStyle(.titleAndIcon)
        .font(DS.Font.bodyStrong)
    }

    /// A word in the controls' place, not a control: its own glass, apart from the two buttons beside it.
    private func callEndedNote(showsQuestion: Bool) -> some View {
        HStack(spacing: DS.Spacing.small) {
            Image(systemName: "phone.down.fill")
                .font(.system(size: 13))
                .foregroundStyle(DS.Color.secondaryText)
            if showsQuestion {
                Text("Call ended. Finish recording?")
                    .font(DS.Font.bodyStrong)
                    .foregroundStyle(DS.Color.primaryText)
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, DS.Spacing.medium)
        .frame(minHeight: Self.buttonHeight, maxHeight: Self.buttonHeight)
        .glassEffect(.regular, in: Capsule())
        .morphs(as: .callNote, in: glass, reduceMotion: reduceMotion)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Call ended. Finish recording?")
        .axLeaf("Stage.CallEnded")
    }

    private var keepRecordingButton: some View {
        Button {
            TakeRemote.keepRecording(model)
        } label: {
            Text("Keep Recording")
        }
        .buttonStyle(GlassCapsuleButtonStyle(height: Self.buttonHeight, horizontalPadding: DS.Spacing.medium))
        .accessibilityLabel("Keep Recording")
        .axLeaf("Stage.Button.KeepRecording")
        .morphs(as: .keepRecording, in: glass, reduceMotion: reduceMotion)
    }

    private func finishButton(_ prompt: CallEndPrompt) -> some View {
        Button {
            TakeRemote.finish(model)
        } label: {
            StageFinishLabel(prompt: prompt)
        }
        .buttonStyle(GlassCapsuleButtonStyle(
            prominence: .tinted(DS.Color.recordingFill),
            height: Self.buttonHeight,
            horizontalPadding: DS.Spacing.medium,
            minWidth: Self.stopWidth
        ))
        .help("Finish recording")
        .accessibilityLabel("Finish Recording")
        .axLeaf("Stage.Button.Finish")
        .morphs(as: .finish, in: glass, reduceMotion: reduceMotion)
    }

    private var markButton: some View {
        let labels = TakeMarkerMenu.groups(labels: model.offeredMarkerLabels, canMark: take.isCapturing) { [model] label in
            TakeRemote.addMarker(model, label: label)
        }
        return Button {
            markerPress.release(groups: labels) { model.addTakeMarker() }
        } label: {
            Label("Mark", systemImage: "flag.fill")
                .symbolEffect(.bounce.up, value: reduceMotion ? 0 : take.markers.count)
        }
        .buttonStyle(GlassCapsuleButtonStyle(height: Self.buttonHeight, horizontalPadding: 18))
        .disabled(!take.isCapturing)
        .help(Self.help(for: .mark))
        .accessibilityLabel("Add Marker")
        .axLeaf("Stage.Button.Mark")
        .markerLabels(labels, press: markerPress)
        .morphs(as: .mark, in: glass, reduceMotion: reduceMotion)
        .tip(.markerLabels, when: take.isCapturing && !labels.isEmpty, used: take.markerLabels.contains { $0 != nil }, arrowEdge: .top)
    }

    private func notesButton(named: Bool) -> some View {
        Button {
            notesShown.toggle()
        } label: {
            HStack(spacing: DS.Spacing.snug) {
                Image(systemName: "note.text")
                    .foregroundStyle(notesShown ? DS.Color.accentInk : DS.Color.primaryText)
                if named { Text("Notes") }
            }
        }
        .buttonStyle(GlassCapsuleButtonStyle(height: Self.buttonHeight, horizontalPadding: 18))
        .help(notesShown ? "Hide Notes" : "Show Notes")
        .accessibilityLabel(notesShown ? "Hide Notes" : "Show Notes")
        .axLeaf("Stage.Button.Notes")
        .morphs(as: .notes, in: glass, reduceMotion: reduceMotion)
    }

    private var discardButton: some View {
        Button {
            discarding = take.takeID
        } label: {
            Label {
                Text("Discard…")
            } icon: {
                Image(systemName: "trash")
                    .font(.system(size: 12))
                    .foregroundStyle(DS.Color.secondaryText)
            }
        }
        .buttonStyle(GlassCapsuleButtonStyle(height: Self.buttonHeight, horizontalPadding: 18))
        .disabled(!take.isCapturing)
        .help("Discard Recording…")
        .accessibilityLabel("Discard Recording…")
        .axLeaf("Stage.Button.Discard")
        .morphs(as: .discard, in: glass, reduceMotion: reduceMotion)
    }

    private var stopButton: some View {
        Button {
            model.stopRecordingAndTranscribe()
        } label: {
            Label("Stop", systemImage: "stop.fill")
        }
        .buttonStyle(GlassCapsuleButtonStyle(
            prominence: .tinted(DS.Color.recordingFill),
            height: Self.buttonHeight,
            horizontalPadding: DS.Spacing.medium,
            minWidth: Self.stopWidth
        ))
        .help(Self.help(for: .stop))
        .accessibilityLabel("Stop Recording")
        .axLeaf("Stage.Button.Stop")
        .morphs(as: .stop, in: glass, reduceMotion: reduceMotion)
    }

    /// Nothing is recorded yet, so the take ends on the spot, with no confirmation and no entry.
    private var cancelButton: some View {
        Button {
            model.cancelArmingTake()
        } label: {
            Label("Cancel", systemImage: "xmark")
        }
        .buttonStyle(GlassCapsuleButtonStyle(height: Self.buttonHeight, horizontalPadding: DS.Spacing.medium, minWidth: Self.stopWidth))
        .keyboardShortcut(Self.cancelShortcut(titleFocused: model.takeTitleHasFocus))
        .help(Self.help(for: .cancel))
        .accessibilityLabel("Cancel Recording")
        .axLeaf("Stage.Button.Cancel")
        .morphs(as: .cancel, in: glass, reduceMotion: reduceMotion)
    }

    /// Esc cancels a take that is still starting, unless the title field has the keyboard: there it only leaves the field.
    nonisolated static func cancelShortcut(titleFocused: Bool) -> KeyboardShortcut? {
        titleFocused ? nil : .cancelAction
    }

    /// Both labels sit in one stack with the unused one hidden, so Pause and Resume take the wider width and Stop never moves.
    private var pauseButton: some View {
        let spoken: LocalizedStringKey = take.isPaused ? "Resume Recording" : "Pause Recording"
        return Button {
            Self.togglePause(model)
        } label: {
            ZStack {
                Label("Pause", systemImage: "pause.fill")
                    .opacity(take.isPaused ? 0 : 1)
                Label {
                    Text("Resume")
                } icon: {
                    Image(systemName: "circle.fill")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(DS.Color.recordingFill)
                }
                .opacity(take.isPaused ? 1 : 0)
            }
            .accessibilityHidden(true)
        }
        .buttonStyle(GlassCapsuleButtonStyle(height: Self.buttonHeight, horizontalPadding: 18))
        .disabled(!take.isCapturing)
        .help(Self.help(for: take.isPaused ? .resume : .pause))
        .accessibilityLabel(spoken)
        .axLeaf("Stage.Button.Pause")
        .morphs(as: .pause, in: glass, reduceMotion: reduceMotion)
    }

    /// Both labels sit in one stack, as Pause's do, so the bar keeps its width as the microphone mutes and unmutes.
    private var muteButton: some View {
        let muted = model.takeMicMuted
        return Button {
            TakeRemote.toggleMicMute(model)
        } label: {
            ZStack {
                Label(String(localized: "Take.MuteMicrophone.Short", defaultValue: "Mute"), systemImage: "mic.fill")
                    .opacity(muted ? 0 : 1)
                Label {
                    Text(String(localized: "Take.UnmuteMicrophone.Short", defaultValue: "Unmute"))
                } icon: {
                    Image(systemName: "mic.slash.fill")
                        .foregroundStyle(DS.Color.warningText)
                }
                .opacity(muted ? 1 : 0)
            }
            .accessibilityHidden(true)
        }
        .buttonStyle(GlassCapsuleButtonStyle(height: Self.buttonHeight, horizontalPadding: 18))
        .disabled(!take.isCapturing)
        .help(TakeRemote.muteTitle(muted: muted))
        .accessibilityLabel(Text(verbatim: TakeRemote.muteTitle(muted: muted)))
        .accessibilityValue(Text(verbatim: TakeRemote.micState(muted: muted)))
        .axLeaf("Stage.Button.Mute")
        .morphs(as: .mute, in: glass, reduceMotion: reduceMotion)
        .tip(.muteMicrophone, when: take.isCapturing, used: muted, arrowEdge: .top)
    }

    private var confirmingDiscard: Binding<Bool> {
        Binding(get: { discarding != nil }, set: { if !$0 { discarding = nil } })
    }

    /// Pause and Space: a recording take pauses, a paused one picks up again.
    static func togglePause(_ model: AppModel) {
        if model.recording?.isPaused == true {
            model.resumeTake()
        } else {
            model.pauseTake()
        }
    }

    /// The confirmation names one take; by the time it is answered a newer take may hold the Stage, and that one stays.
    @discardableResult
    static func discard(_ takeID: Int, model: AppModel) async -> Bool {
        guard model.recording?.takeID == takeID else { return false }
        await model.discardTake()
        return true
    }
}

private extension View {
    /// Ties the control's glass to its shape in the bar's container; under Reduce Motion the glass fades in and out instead.
    func morphs(as control: StageControls.Control, in namespace: Namespace.ID, reduceMotion: Bool) -> some View {
        glassEffectID(StageControls.glassShape(control, reduceMotion: reduceMotion), in: namespace)
            .glassEffectTransition(reduceMotion ? .materialize : .matchedGeometry)
    }
}
