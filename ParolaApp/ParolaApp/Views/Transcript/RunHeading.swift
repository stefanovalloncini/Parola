import SwiftUI
import ParolaCore

/// Stands where the transcript's name and its line will, while the text comes in: the same type and the same places, so the end of the run moves nothing.
/// It stays put while the text runs under it, and `RunHeadingSpace` keeps its place among the lines.
struct RunHeading: View {
    /// The text has moved under it: the name takes one small row and leaves the page to the text.
    var isCompact = false

    /// What it takes of the page once it gives way: one row of name, its line, and the gap.
    static let compactHeight = DS.Spacing.regular + 18 + DS.Spacing.tight + 15 + DS.Layout.transcriptTitleGap

    @Environment(AppModel.self) private var model
    /// The run is over before this heading has faded into the finished page's.
    @State private var lastName = ""

    var body: some View {
        let name = Self.name(of: model)
        RunHeadingShape(name: name.isEmpty ? lastName : name, isCompact: isCompact) {
            if model.runIsOnScreen { RunStatusLine() } else { Text(verbatim: " ") }
        }
        .background(alignment: .top) { ground }
        .overlay(alignment: .bottomLeading) { if model.runIsOnScreen { RunCaret() } }
        .onChange(of: name, initial: true) { _, name in
            if !name.isEmpty { lastName = name }
        }
        .accessibilityElement(children: .contain)
        .axLeaf("Run.Heading.Title")
    }

    /// The page's own colour behind the heading and up under the toolbar, thinning out in the gap over the first line.
    private var ground: some View {
        VStack(spacing: 0) {
            DS.Palette.page
            LinearGradient(colors: [DS.Palette.page, DS.Palette.page.opacity(0)], startPoint: .top, endPoint: .bottom)
                .frame(height: DS.Layout.transcriptTitleGap)
        }
        .padding(.horizontal, -DS.Spacing.large)
        .ignoresSafeArea(edges: .top)
    }

    /// The name the finished page will open under: the entry's, the take's, the link's own title, or the file's without its extension.
    @MainActor
    static func name(of model: AppModel) -> String {
        if let title = model.rerunEntryTitle ?? model.runRowName { return title }
        guard case .transcribing(let file) = model.phase else { return "" }
        if let take = model.recordedTake, take.file == file { return take.title }
        return name(of: file)
    }

    private static func name(of file: URL) -> String {
        guard file.isFileURL else { return LinkDownloadFailure.site(for: file) ?? file.absoluteString }
        return file.deletingPathExtension().lastPathComponent
    }
}

/// The heading's room at the top of the lines.
struct RunHeadingSpace: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        RunHeadingShape(name: RunHeading.name(of: model)) { Text(verbatim: " ") }
            .hidden()
    }
}

private struct RunHeadingShape<Line: View>: View {
    let name: String
    var isCompact = false
    @ViewBuilder let line: Line

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.tight) {
            if isCompact {
                Text(verbatim: name)
                    .font(DS.Font.heading)
                    .foregroundStyle(DS.Color.primaryText)
                    .lineLimit(1)
                    .help(name)
                    .transition(.opacity)
            } else {
                let (font, tracking) = TranscriptTitleHeading.type(for: name)
                Text(verbatim: name)
                    .font(font)
                    .tracking(tracking)
                    .foregroundStyle(DS.Color.primaryText)
                    .fixedSize(horizontal: false, vertical: true)
                    .transition(.opacity)
            }
            line.font(DS.Font.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, isCompact ? DS.Spacing.regular : DS.Layout.transcriptTop)
        .padding(.bottom, DS.Layout.transcriptTitleGap)
    }
}

/// The one view that reads a run's progress, which arrives several times a second.
private struct RunStatusLine: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var eta = ETACalculator.decoding
    @State private var finishAt: Date?
    @State private var startedAt = Date.now
    @State private var isFinishing = false

    private var status: RunStatus? {
        RunStatus.of(
            phase: model.transcriptRoutePhase, stage: model.fileTranscribeStage, preparing: model.filePreparingFraction,
            fraction: model.fileTranscribeFraction, finishing: isFinishing, captions: model.isFetchingCaptions
        )
    }

    var body: some View {
        let status = status
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            if let status {
                Text(verbatim: status.step)
                    .glint(status.isWaiting)
                    .contentTransition(.opacity)
                if let fraction = status.fraction {
                    Text(verbatim: " · " + AppFormat.percent(fraction))
                        .contentTransition(reduceMotion ? .identity : .numericText())
                    if let finishAt { timeLeft(until: finishAt) }
                }
                if model.runsSlowedForCall {
                    Text(verbatim: " · ")
                    Text("Slowed down during your call")
                        .help("Parola leaves the Mac to your call and goes back to full speed when it ends.")
                        .axLeaf("Transcribing.Label.SlowedForCall")
                }
            }
            Spacer(minLength: DS.Spacing.medium)
            stopButton
        }
        .font(DS.Font.secondary)
        .monospacedDigit()
        .foregroundStyle(DS.Color.secondaryText)
        .lineLimit(1)
        .animation(reduceMotion ? nil : DS.Motion.crossfade, value: status?.step)
        .onChange(of: model.fileEtaFraction ?? status?.fraction, initial: true) { _, fraction in follow(fraction) }
        .onChange(of: status?.step) { _, _ in
            eta = .decoding
            finishAt = nil
        }
        .task(id: model.fileTranscribeFraction) { await watchForTheEnd() }
    }

    private func timeLeft(until date: Date) -> some View {
        TimelineView(.periodic(from: startedAt, by: 1)) { context in
            let seconds = date.timeIntervalSince(context.date)
            if seconds >= 1 {
                HStack(spacing: 0) {
                    Text(verbatim: " · ")
                    Text("\(ETACalculator.format(seconds)) left")
                }
            }
        }
    }

    @ViewBuilder
    private var stopButton: some View {
        if let take = model.recordedTake, case .transcribing(take.file) = model.transcriptRoutePhase {
            Button("Stop Transcribing") { model.stopTranscribingTake() }
                .help("The recording stays in your library.")
                .buttonStyle(.link)
                .axLeaf("Transcribing.Button.StopTranscribing")
        } else {
            Button("Cancel") { model.cancelCurrentWork() }
                .buttonStyle(.link)
                .axLeaf("Transcribing.Button.Cancel")
        }
    }

    private func follow(_ fraction: Double?) {
        guard let fraction else {
            eta.reset()
            finishAt = nil
            return
        }
        eta.observe(progress: fraction)
        finishAt = eta.projectedFinish()
    }

    private func watchForTheEnd() async {
        if isFinishing { isFinishing = false }
        guard let progress = model.fileTranscribeFraction, progress >= 0.9 else { return }
        let elapsed = Date.now.timeIntervalSince(startedAt)
        try? await Task.sleep(for: .seconds(RunStatus.finishingStall(elapsed: elapsed, progress: progress)))
        if !Task.isCancelled { isFinishing = true }
    }
}

private extension View {
    /// A light crossing words that have no number to count, held still under Reduce Motion and out of sight.
    func glint(_ isOn: Bool) -> some View {
        modifier(Glint(isOn: isOn))
    }
}

private struct Glint: ViewModifier {
    let isOn: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        if isOn, !reduceMotion {
            content.phaseAnimator([0.0, 1.0]) { text, phase in
                text.mask {
                    LinearGradient(
                        stops: [
                            .init(color: .black, location: 0),
                            .init(color: .black, location: max(0, phase * 1.4 - 0.4)),
                            .init(color: .black.opacity(0.4), location: min(1, max(0, phase * 1.4 - 0.2))),
                            .init(color: .black, location: min(1, phase * 1.4)),
                            .init(color: .black, location: 1),
                        ],
                        startPoint: .leading, endPoint: .trailing
                    )
                }
            } animation: { phase in phase == 0 ? nil : .linear(duration: 1.6) }
        } else {
            content
        }
    }
}

/// Blinks where the first line will stand, until it does.
private struct RunCaret: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// From the heading's foot to the first line's text, under its time.
    private static let drop: CGFloat = 34

    var body: some View {
        if model.liveRun.transcript.segments.isEmpty, !RunTail.isWriting(phase: model.transcriptRoutePhase, stage: model.fileTranscribeStage) {
            TimelineView(.periodic(from: .now, by: StreamingReveal.caretBlinkPeriod)) { context in
                let beat = Int(context.date.timeIntervalSinceReferenceDate / StreamingReveal.caretBlinkPeriod)
                Capsule()
                    .fill(DS.Color.accentInk)
                    .frame(width: 2, height: 20)
                    .opacity(reduceMotion || beat.isMultiple(of: 2) ? 1 : 0)
            }
            .offset(y: Self.drop)
            .accessibilityHidden(true)
        }
    }
}
