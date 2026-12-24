import AVFoundation
import SwiftUI
import ParolaCore

struct RecordingDiscardGate {
    private(set) var isConfirming = false

    mutating func requestDiscard() { isConfirming = true }

    mutating func keep() { isConfirming = false }

    mutating func confirm(discard: () -> Void) {
        guard isConfirming else { return }
        isConfirming = false
        discard()
    }
}

struct RecordingSheet: View {
    var onChooseModel: () -> Void = {}
    @Environment(\.dismiss) private var dismiss
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var gate = RecordingDiscardGate()
    @State private var showingPocketMode = false
    @State private var showingNotes = false
    /// The take ended under someone who was writing: the sheet stays until they tap Done.
    @State private var waitsForWriter = false
    @State private var finishingTakesLong = false
    @State private var height: CGFloat = 0
    @FocusState private var focusedNote: TakeNote.ID?
    @ScaledMetric(relativeTo: .largeTitle) private var timerSize: CGFloat = 56
    /// The least height that holds the clock, the controls and a line or two of notes.
    @ScaledMetric(relativeTo: .largeTitle) private var notepadHeight: CGFloat = 320

    private var coordinator: TranscriptionCoordinator { model.coordinator }

    var body: some View {
        NavigationStack {
            Group {
                switch coordinator.takePhase {
                case .failed(let message) where focusedNote == nil && !waitsForWriter:
                    failure(message)
                default:
                    recording
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { requestDiscard() } label: { Image(systemName: "xmark") }
                        .accessibilityLabel(waitsForWriter || isFinishing ? Text("Close") : Text("Discard recording"))
                        .confirmationDialog(
                            "Discard this recording?",
                            isPresented: Binding(get: { gate.isConfirming }, set: { if !$0 { gate.keep() } }),
                            titleVisibility: .visible
                        ) {
                            Button("Discard Recording", role: .destructive) { gate.confirm(discard: discard) }
                            Button("Keep Recording", role: .cancel) { gate.keep() }
                        } message: {
                            if !coordinator.notes.isEmpty { Text("The audio and any notes are deleted.") }
                        }
                }
            }
            .alert(
                "Can’t dictate now",
                isPresented: Binding(get: { model.dictation.takeRefusal != nil }, set: { if !$0 { model.dictation.takeRefusal = nil } }),
                presenting: model.dictation.takeRefusal
            ) { _ in
                Button("OK", role: .cancel) {}
            } message: { Text($0) }
            .onChange(of: coordinator.takePhase) { _, phase in
                switch phase {
                case .idle, .failed: waitsForWriter = focusedNote != nil
                default: waitsForWriter = false
                }
                if phase == .idle, !waitsForWriter { dismiss() }
                switch phase {
                case .recording, .downloadingModel: break
                default: showingPocketMode = false
                }
            }
            .fullScreenCover(isPresented: $showingPocketMode) {
                PocketModeView(
                    elapsed: { coordinator.elapsedSeconds() ?? 0 },
                    isPaused: coordinator.isPaused,
                    stop: {
                        showingPocketMode = false
                        coordinator.stopRecording()
                    },
                    leave: { showingPocketMode = false }
                )
            }
        }
        .interactiveDismissDisabled((isTakeInFlight && !isFinishing) || focusedNote != nil)
        .task(id: isFinishing) {
            finishingTakesLong = false
            guard isFinishing, (try? await Task.sleep(for: .seconds(2))) != nil else { return }
            finishingTakesLong = true
        }
        .cellularDownloadPrompt(model.downloadGate)
    }

    private var isTakeInFlight: Bool { coordinator.hasTake || coordinator.takePhase.isBusy }

    private func requestDiscard() {
        if isFinishing {
            dismiss()
        } else if isTakeInFlight {
            gate.requestDiscard()
        } else if waitsForWriter {
            finishWriting()
        } else {
            discard()
        }
    }

    /// Back to what the end of the take would have shown: the library, or why it failed.
    private func finishWriting() {
        focusedNote = nil
        waitsForWriter = false
        if coordinator.takePhase == .idle { dismiss() }
    }

    private func discard() {
        coordinator.cancelRecording()
        coordinator.reset()
        dismiss()
    }

    private var isFinishing: Bool { coordinator.takePhase == .finishing }

    private var isPreparing: Bool {
        switch coordinator.takePhase {
        case .recording, .downloadingModel: coordinator.levelMeter?.firstReadingAt == nil && coordinator.liveSegments.isEmpty && coordinator.livePartialText.isEmpty
        default: false
        }
    }

    private var recording: some View {
        VStack(spacing: 0) {
            if !isCramped {
                timer
                    .padding(.top, DS.Spacing.large)
                statusLine
                    .padding(.top, DS.Spacing.snug)
            }
            if showingNotes {
                notepad
                    .padding(.top, DS.Spacing.regular)
            } else {
                if saysItCanBeLeft, !isCramped {
                    leaveNote
                        .frame(minHeight: Self.waveformHeight)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, DS.Spacing.large)
                } else if hasRoomForWaveform {
                    waveform
                        .padding(.top, DS.Spacing.large)
                }
                liveText
                    .padding(.top, DS.Spacing.large)
            }
            if isCramped {
                compactControls
            } else if waitsForWriter {
                doneButton
                    .controlSize(.large)
                    .padding(.vertical, DS.Spacing.large)
            } else {
                controls
                    .padding(.top, DS.Spacing.large)
                modeButtons
            }
        }
        .frame(minHeight: 0, maxHeight: .infinity)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
        .sensoryFeedback(.impact(weight: .light), trigger: coordinator.captureIsUp) { _, up in up }
        .sensoryFeedback(.selection, trigger: coordinator.takeMarkers.count) { _, count in count > 0 }
    }

    @ViewBuilder
    private var timer: some View {
        if isPreparing {
            VStack(spacing: DS.Spacing.regular) {
                Text("Getting ready…")
                    .font(.system(size: 28, weight: .light, design: .rounded))
                    .foregroundStyle(.secondary)
                downloadProgress
            }
        } else {
            TimelineView(.periodic(from: .now, by: 1)) { _ in
                clock
                    .font(.system(size: timerSize, weight: .light, design: .rounded))
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                    .padding(.horizontal, DS.Layout.screenMargin)
            }
        }
    }

    @ViewBuilder
    private var downloadProgress: some View {
        if case .downloadingModel(let name, let progress) = coordinator.takePhase {
            ProgressView(value: progress)
                .tint(DS.Color.accentFill)
                .frame(width: 220)
            Text("Downloading \(AppModel.modelLabel(name)) · \(progress.formatted(.percent.precision(.fractionLength(0))))")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, DS.Spacing.large)
        }
    }

    private var clock: some View {
        Text(ClockTime.string(coordinator.takeSeconds()))
            .monospacedDigit()
            .contentTransition(.numericText())
            .foregroundStyle(coordinator.isPaused ? Color.secondary : Color.primary)
            .accessibilityLabel(Text("Recording time"))
    }

    @ViewBuilder
    private var statusLine: some View {
        if waitsForWriter {
            Group {
                if case .failed(let message) = coordinator.takePhase {
                    Text(message)
                } else {
                    Text("The recording is saved. Tap Done when you finish writing.")
                }
            }
            .font(.footnote)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .padding(.horizontal, DS.Spacing.large)
        } else if !isPreparing {
            VStack(spacing: DS.Spacing.snug) {
                HStack(spacing: DS.Spacing.small) {
                    StatusDot(isPulsing: !coordinator.isPaused && !isFinishing && !reduceMotion)
                        .opacity(coordinator.isPaused ? 0 : 1)
                    if isFinishing {
                        Text("Finishing…").foregroundStyle(.secondary)
                    } else if coordinator.isPaused {
                        Text("PAUSED").fontWeight(.bold).foregroundStyle(.secondary)
                    } else {
                        Text("REC").fontWeight(.bold).foregroundStyle(DS.Color.recordingFill)
                        Text("· \(Self.inputName)").foregroundStyle(.secondary)
                    }
                }
                .font(.footnote)
                if let note = coordinator.interruptionNote, coordinator.isPaused {
                    Text(note)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, DS.Spacing.large)
                }
                if saysItCanBeLeft, showingNotes { leaveNote.fixedSize(horizontal: false, vertical: true) }
                if coordinator.modelIsMissing, !isFinishing {
                    Text(coordinator.downloadIsPutOff
                        ? "Recording without words, because the model isn’t downloaded. You can transcribe it later."
                        : "The model couldn’t be downloaded. The recording goes on, and you can transcribe it later.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, DS.Spacing.large)
                }
                downloadProgress
            }
        }
    }

    private var saysItCanBeLeft: Bool { isFinishing && finishingTakesLong && coordinator.keepsAudio }

    /// Stands where the waveform was, which has nothing left to draw, so that the page doesn't move.
    private var leaveNote: some View {
        Text("The audio is kept. You can leave this page while the last words are written.")
            .font(.footnote)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .padding(.horizontal, DS.Spacing.large)
    }

    private static let waveformHeight: CGFloat = 64

    private static var inputName: String {
        AVAudioSession.sharedInstance().currentRoute.inputs.first?.portName ?? String(localized: "Microphone")
    }

    private var waveform: some View {
        GeometryReader { proxy in
            let barWidth: CGFloat = 3
            let spacing: CGFloat = 2
            let capacity = max(8, Int((proxy.size.width + spacing) / (barWidth + spacing)))
            ZStack(alignment: .trailing) {
                if coordinator.isPaused || isPreparing {
                    WaveformHistory(
                        samples: Array(repeating: 0, count: capacity),
                        barWidth: barWidth, spacing: spacing, maxHeight: Self.waveformHeight, idleHeight: 3, fill: .secondary
                    )
                } else {
                    WaveformHistory(
                        meter: coordinator.levelMeter,
                        capacity: capacity,
                        barWidth: barWidth, spacing: spacing, maxHeight: Self.waveformHeight, idleHeight: 3, fill: .secondary
                    )
                }
                Capsule().fill(DS.Color.recordingFill).frame(width: 2, height: Self.waveformHeight)
                    .opacity(coordinator.isPaused || isPreparing ? 0 : 1)
            }
            .frame(maxWidth: .infinity)
        }
        .frame(height: Self.waveformHeight)
        .padding(.horizontal, DS.Spacing.large)
        .accessibilityHidden(true)
    }

    private var hasWords: Bool { !coordinator.liveSegments.isEmpty || !coordinator.livePartialText.isEmpty }

    /// Before the first words the page says that it listens.
    private var moreWordsCome: Bool {
        guard !coordinator.modelIsMissing, !coordinator.isPaused else { return false }
        return switch coordinator.takePhase {
        case .recording: hasWords
        case .finishing: true
        default: false
        }
    }

    private var liveText: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DS.Spacing.regular) {
                if !isPreparing, !isFinishing, !coordinator.modelIsMissing, !hasWords {
                    Text("Listening…")
                        .foregroundStyle(DS.Color.liveTail)
                }
                ForEach(coordinator.liveSegments) { segment in
                    Text(segment.text.trimmingCharacters(in: .whitespacesAndNewlines))
                        .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .bottom)))
                }
                if !coordinator.livePartialText.isEmpty {
                    Text(coordinator.livePartialText)
                        .foregroundStyle(DS.Color.liveTail)
                }
                if moreWordsCome { RunTail(lines: typeSize.isAccessibilitySize ? 1 : 2) }
            }
            .font(.title3)
            .lineSpacing(4)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, DS.Spacing.large)
            .animation(reduceMotion ? DS.Motion.crossfade : .easeOut(duration: 0.3), value: coordinator.liveSegments.count)
        }
        .defaultScrollAnchor(.bottom)
        .mask(alignment: .top) {
            VStack(spacing: 0) {
                LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom).frame(height: 32)
                Rectangle()
            }
        }
    }

    // MARK: - Notes

    private var notepad: some View {
        ScrollViewReader { proxy in
            ScrollView {
                NoteLines(draft: coordinator.notes, focused: $focusedNote, writeRequest: 1)
                    .id(ObjectIdentifier(coordinator.notes))
                    .padding(.horizontal, DS.Spacing.large)
            }
            .defaultScrollAnchor(.bottom, for: .initialOffset)
            .defaultScrollAnchor(.bottom, for: .sizeChanges)
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: focusedNote) { _, line in
                if let line { proxy.scrollTo(line) }
            }
        }
    }

    /// With the keyboard up on a small screen, or on its side at the largest text sizes, the clock joins the controls in one row.
    private var isCramped: Bool { height > 0 && height < (showingNotes ? notepadHeight : notepadHeight * 0.9) }

    private var hasRoomForWaveform: Bool { height == 0 || height >= notepadHeight + Self.waveformHeight + DS.Spacing.large }

    private var compactControls: some View {
        HStack(spacing: DS.Spacing.regular) {
            TimelineView(.periodic(from: .now, by: 1)) { _ in
                clock
                    .font(.title3)
                    .lineLimit(1)
                    .minimumScaleFactor(0.4)
            }
            Spacer(minLength: 0)
            if waitsForWriter {
                doneButton
            } else {
                takeButtons(side: 44, stopSide: 44)
                notesButton
                    .labelStyle(.iconOnly)
                    .font(.system(size: 18))
                    .frame(width: 44)
            }
        }
        .padding(.horizontal, DS.Layout.screenMargin)
        .padding(.vertical, DS.Spacing.snug)
    }

    private var notesButton: some View {
        Button { showingNotes.toggle() } label: {
            Label("Notes", systemImage: "note.text")
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(showingNotes ? DS.Color.accentInk : Color.secondary)
        .disabled(isPreparing && !showingNotes)
        .accessibilityAddTraits(showingNotes ? .isSelected : [])
    }

    private var doneButton: some View {
        Button { finishWriting() } label: { Text("Done").font(.headline).padding(.horizontal, DS.Spacing.regular) }
            .buttonStyle(.borderedProminent)
            .buttonBorderShape(.capsule)
    }

    // MARK: - Controls

    private var controls: some View {
        HStack(spacing: 32) {
            takeButtons(side: 60, stopSide: 76)
        }
    }

    private func takeButtons(side: CGFloat, stopSide: CGFloat) -> some View {
        Group {
            Button { coordinator.setPaused(!coordinator.isPaused) } label: {
                Image(systemName: coordinator.isPaused ? "play.fill" : "pause.fill")
                    .font(.system(size: side * 0.37))
                    .contentTransition(.symbolEffect(.replace))
                    .frame(width: side, height: side)
                    .contentShape(.circle)
                    .glassEffect(.regular.interactive(), in: .circle)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(coordinator.isPaused ? Text("Resume recording") : Text("Pause recording"))

            Button {
                focusedNote = nil
                coordinator.stopRecording()
            } label: {
                ZStack {
                    if isFinishing {
                        ProgressView().tint(.white)
                    } else {
                        Image(systemName: "stop.fill").font(.system(size: stopSide * 0.34)).foregroundStyle(.white)
                    }
                }
                .frame(width: stopSide, height: stopSide)
                .background(Circle().fill(DS.Color.recordingFill))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("Stop and transcribe"))

            Button { coordinator.markMoment() } label: {
                Image(systemName: "flag.fill")
                    .font(.system(size: side * 0.37))
                    .frame(width: side, height: side)
                    .contentShape(.circle)
                    .glassEffect(.regular.interactive(), in: .circle)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("Mark this moment"))
        }
        .disabled(isFinishing || isPreparing)
        .opacity(isFinishing ? DS.Opacity.disabled : 1)
    }

    private var modeButtons: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: DS.Spacing.xlarge) {
                if hasPocketMode { pocketModeButton }
                notesButton
            }
            VStack(spacing: 0) {
                if hasPocketMode { pocketModeButton }
                notesButton
            }
        }
        .font(.subheadline)
        // The words being said need the room more.
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
    }

    private var hasPocketMode: Bool { UIDevice.current.userInterfaceIdiom == .phone }

    private var pocketModeButton: some View {
        Button { showingPocketMode = true } label: {
            Label("Pocket mode", systemImage: "iphone.gen3")
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .disabled(isFinishing || isPreparing)
        .opacity(isFinishing ? DS.Opacity.disabled : 1)
    }

    private var failureTitle: Text {
        coordinator.takeSeconds() > 0 ? Text("The recording stopped") : Text("Recording couldn’t start")
    }

    private func failure(_ message: String) -> some View {
        ViewThatFits(in: .vertical) {
            failurePage(message)
            ScrollView { failurePage(message) }
        }
    }

    private func failurePage(_ message: String) -> some View {
        let microphoneIsOff = message == TranscriptionCoordinator.microphoneIsOff
        return VStack(spacing: 0) {
            Spacer()
            Image(systemName: microphoneIsOff ? "mic.slash" : "exclamationmark.triangle.fill")
                .font(.system(size: 40))
                .foregroundStyle(.orange)
                .accessibilityHidden(true)
            failureTitle
                .font(.title3.weight(.semibold))
                .multilineTextAlignment(.center)
                .padding(.top, DS.Spacing.regular)
                .padding(.horizontal, DS.Spacing.large)
            Text(message)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.top, DS.Spacing.snug)
                .padding(.horizontal, DS.Spacing.large)
            VStack(spacing: DS.Spacing.regular) {
                if microphoneIsOff {
                    Button {
                        if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                    } label: {
                        Text("Open Settings").font(.headline).frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                } else {
                    Button {
                        coordinator.reset()
                        coordinator.startRecording()
                    } label: {
                        Text("Try Again").font(.headline).frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    Button {
                        coordinator.reset()
                        onChooseModel()
                    } label: {
                        Text("Choose Another Model").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                }
            }
            .buttonBorderShape(.capsule)
            .controlSize(.large)
            .padding(.top, DS.Spacing.large)
            .padding(.horizontal, DS.Spacing.xlarge)
            Spacer()
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }
}

private struct StatusDot: View {
    let isPulsing: Bool
    @State private var dim = false

    var body: some View {
        Circle()
            .fill(DS.Color.recordingFill)
            .frame(width: 8, height: 8)
            .opacity(isPulsing && dim ? 0.35 : 1)
            .animation(isPulsing ? .easeInOut(duration: 1.2).repeatForever(autoreverses: true) : .default, value: dim)
            .onAppear { dim = true }
    }
}
