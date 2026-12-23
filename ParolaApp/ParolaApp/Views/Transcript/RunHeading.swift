import SwiftUI
import ParolaCore

/// Stands where the transcript's name and its line will, while the text comes in: the same type and the same places, so the end of the run moves nothing.
/// It stays put while the text runs under it, and `RunHeadingSpace` keeps its place among the lines.
struct RunHeading: View {
    /// The text has moved under it: the name takes one small row and leaves the page to the text.
    var isCompact = false
    /// The text is whole, and for a moment the line says so.
    var isDone = false

    /// What it takes of the page once it gives way: one row of name, its line, and the gap.
    static let compactHeight = DS.Spacing.regular + 18 + DS.Spacing.tight + 15 + DS.Layout.transcriptTitleGap

    /// How much further the text fades once it runs under the heading, so no line is cut in half by the progress.
    private static let softEdge: CGFloat = 12

    @Environment(AppModel.self) private var model
    /// The run is over before this heading has faded into the finished page's.
    @State private var lastName = ""

    var body: some View {
        let name = Self.name(of: model)
        RunHeadingShape(name: name.isEmpty ? lastName : name, isCompact: isCompact) {
            if model.runIsOnScreen {
                RunStatusLine()
            } else if isDone {
                RunDoneLine(seconds: model.transcript?.transcriptionSeconds)
            } else {
                Text(verbatim: " ")
            }
        }
        .background(alignment: .top) { ground }
        .onChange(of: name, initial: true) { _, name in
            if !name.isEmpty { lastName = name }
        }
        .accessibilityElement(children: .contain)
        .axLeaf("Run.Heading.Title")
    }

    /// The page's own colour behind the heading and up under the toolbar, thinning out in the gap over the first line, under the progress.
    /// At the top of a finished page it covers the whole gap, where a line about the previous transcript may already stand.
    private var ground: some View {
        VStack(spacing: 0) {
            DS.Palette.page
            if !isDone || isCompact {
                LinearGradient(colors: [DS.Palette.page, DS.Palette.page.opacity(0)], startPoint: .top, endPoint: .bottom)
                    .frame(height: DS.Layout.transcriptTitleGap - RunProgressLine.drop - RunProgressLine.height + (isCompact ? Self.softEdge - DS.Spacing.tight : 0))
            }
        }
        .padding(.bottom, isCompact ? -Self.softEdge : 0)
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

/// How far the run has got, over the column's width in the gap under the heading's line, so it takes no room of its own.
private struct RunProgressLine: View {
    /// Nil while there is nothing to count, which the bar shows by sweeping.
    let fraction: Double?

    static let height: CGFloat = 3
    static let drop: CGFloat = DS.Spacing.small

    var body: some View {
        DSProgressBar(value: fraction, height: Self.height, fillsOnLayer: true)
            .offset(y: Self.drop + Self.height)
    }
}

/// For a moment after the last word, where the line of a finished transcript will stand.
private struct RunDoneLine: View {
    let seconds: Double?

    /// Less than a second would read as 0:00.
    private var words: String {
        guard let seconds, seconds >= 1 else { return String(localized: "Transcription finished.") }
        return String(localized: "Done in \(ETACalculator.format(seconds))")
    }

    var body: some View {
        HStack(spacing: DS.Spacing.tight) {
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(DS.Color.successText)
            Text(verbatim: words)
                .foregroundStyle(DS.Color.primaryText)
                .monospacedDigit()
        }
        .lineLimit(1)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .bottom) { RunProgressLine(fraction: 1) }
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

    /// The speaker models still on their way when the run needs them.
    private var awaited: Download? {
        model.fileTranscribeStage == .detectingSpeakers ? model.modelDownload.speakers.forFiles : nil
    }

    private var status: RunStatus? {
        if let awaited { return .waiting(for: awaited) }
        return RunStatus.of(
            phase: model.transcriptRoutePhase, stage: model.fileTranscribeStage, preparing: model.filePreparingFraction,
            fraction: model.fileTranscribeFraction, finishing: isFinishing, captions: model.isFetchingCaptions
        )
    }

    var body: some View {
        let status = status
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            if let status {
                Group {
                    Text(verbatim: status.step)
                        .contentTransition(.opacity)
                    if let fraction = status.fraction {
                        Text(verbatim: " · " + AppFormat.percent(fraction))
                            .contentTransition(reduceMotion ? .identity : .numericText())
                    }
                }
                .foregroundStyle(DS.Color.primaryText)
                if status.fraction != nil {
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
            if let awaited { DownloadAnywayButton(download: awaited, lane: model.modelDownload.lane).padding(.trailing, DS.Spacing.small) }
            stopButton
        }
        .font(DS.Font.secondary)
        .monospacedDigit()
        .foregroundStyle(DS.Color.secondaryText)
        .lineLimit(1)
        .animation(reduceMotion ? nil : DS.Motion.crossfade, value: status?.step)
        .overlay(alignment: .bottom) { RunProgressLine(fraction: status?.fraction) }
        .onChange(of: awaited == nil ? model.fileEtaFraction ?? status?.fraction : status?.fraction, initial: true) { _, fraction in follow(fraction) }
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

    /// Taller than its line, which keeps the height the finished page's has.
    private var stopButton: some View {
        Group {
            if let take = model.recordedTake, case .transcribing(take.file) = model.transcriptRoutePhase {
                Button("Stop Transcribing") { model.stopTranscribingTake() }
                    .help("The recording stays in your library.")
                    .axLeaf("Transcribing.Button.StopTranscribing")
            } else {
                Button("Cancel") { model.cancelCurrentWork() }
                    .axLeaf("Transcribing.Button.Cancel")
            }
        }
        .buttonStyle(FilterChipStyle(showsChevron: false))
        .fixedSize()
        .padding(.vertical, -DS.Spacing.small)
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
