import SwiftUI
import ParolaCore

/// The main window's Compare with Previous: the entry it compares, its two transcripts and how they differ.
@MainActor
@Observable
final class TranscriptComparison {
    enum Side {
        case previous, current
    }

    /// Words shown either side of a change.
    static let context = 6

    private(set) var entryID: LibraryEntry.ID?
    private(set) var pair: TranscriptPair?
    private(set) var diff: TranscriptDiff?
    private(set) var excerpts: [TranscriptDiff.Excerpt] = []
    /// The change Next Change and Previous Change move from; nil until one is picked.
    private(set) var focusedChange: Int?
    private(set) var isKeeping = false
    /// What Keep This One on the previous side is asking about.
    var losses: [KeepPreviousLoss]?
    var showsAll = false {
        didSet { if showsAll != oldValue { cut() } }
    }
    var ignoresPunctuationAndCase = true {
        didSet { if ignoresPunctuationAndCase != oldValue { compare() } }
    }
    @ObservationIgnored private var work: Task<Void, Never>?
    @ObservationIgnored private var generation = 0

    func isShowing(_ entryID: LibraryEntry.ID?) -> Bool {
        entryID != nil && self.entryID == entryID
    }

    func open(_ model: AppModel) {
        guard let id = model.selectedEntryID, model.openEntryPreviousTranscript != nil else { return }
        close()
        entryID = id
        let opened = generation
        work = Task { [weak self] in
            await model.flushPendingTranscriptSave()
            let pair = await model.transcriptPair()
            guard let self, generation == opened else { return }
            guard let pair else { return close() }
            self.pair = pair
            compare()
        }
    }

    func close() {
        work?.cancel()
        generation &+= 1
        entryID = nil
        pair = nil
        diff = nil
        excerpts = []
        focusedChange = nil
        losses = nil
    }

    /// For a render or a test: shows a pair already loaded.
    func show(_ pair: TranscriptPair, diff: TranscriptDiff) {
        close()
        entryID = pair.entryID
        self.pair = pair
        self.diff = diff
        cut()
    }

    private func compare() {
        guard let pair else { return }
        generation &+= 1
        let asked = generation
        let options: TranscriptDiff.Options = ignoresPunctuationAndCase ? .tolerant : .exact
        work = Task { [weak self] in
            let diff = try? await OffMain.io {
                TranscriptDiff(previous: pair.previous.transcript, current: pair.current.transcript, options: options)
            }
            guard let self, generation == asked, let diff else { return }
            self.diff = diff
            focusedChange = nil
            cut()
        }
    }

    private func cut() {
        guard let diff else { return }
        excerpts = showsAll ? diff.excerptsShowingAll() : diff.excerpts(context: Self.context)
    }

    var changeCount: Int { diff?.changes.count ?? 0 }

    func step(forward: Bool) {
        let count = changeCount
        guard count > 0 else { return }
        guard let focusedChange else {
            focusedChange = forward ? 0 : count - 1
            return
        }
        self.focusedChange = forward ? min(focusedChange + 1, count - 1) : max(focusedChange - 1, 0)
    }

    func canStep(forward: Bool) -> Bool {
        guard changeCount > 0 else { return false }
        guard let focusedChange else { return true }
        return forward ? focusedChange < changeCount - 1 : focusedChange > 0
    }

    func focus(_ change: Int) {
        focusedChange = change
    }

    var focusedExcerptID: TranscriptDiff.Excerpt.ID? {
        guard let focusedChange else { return nil }
        return excerpts.first { $0.changes.contains(focusedChange) }?.id
    }

    func keep(_ side: Side, model: AppModel, confirmed: Bool = false) {
        guard !isKeeping, isShowing(model.selectedEntryID) else { return }
        if side == .previous, !confirmed, let previous = pair?.previous.transcript {
            let losses = model.lossesOfKeepingPrevious(previous)
            guard losses.isEmpty else {
                self.losses = losses
                return
            }
        }
        isKeeping = true
        Task {
            let kept = await (side == .previous ? model.keepPreviousTranscript() : model.keepCurrentTranscript())
            isKeeping = false
            guard kept else { return }
            close()
            announce(side == .previous
                ? String(localized: "The previous transcript is back.")
                : String(localized: "The current transcript stays."))
        }
    }
}

private struct TranscriptComparisonKey: FocusedValueKey {
    typealias Value = TranscriptComparison
}

extension FocusedValues {
    var transcriptComparison: TranscriptComparison? {
        get { self[TranscriptComparisonKey.self] }
        set { self[TranscriptComparisonKey.self] = newValue }
    }
}

/// Closes the comparison when another entry opens; a view of its own, so the window's body doesn't follow the selection.
struct ComparisonSelectionWatch: View {
    let comparison: TranscriptComparison
    @Environment(AppModel.self) private var model

    var body: some View {
        Color.clear
            .onChange(of: model.selectedEntryID) { _, _ in comparison.close() }
            .onChange(of: model.entryTrims.swaps) { _, _ in comparison.close() }
            .onReceive(NotificationCenter.default.publisher(for: .parolaOpenComparison)) { _ in comparison.open(model) }
            .accessibilityHidden(true)
    }
}

extension Notification.Name {
    /// The bridge's Compare with Previous, which only the main window's comparison can answer.
    static let parolaOpenComparison = Notification.Name("app.parola.openComparison")
}

/// Transcript ▸ Compare with Previous, which the main window's comparison answers.
struct CompareWithPreviousMenuItem: View {
    let model: AppModel
    @FocusedValue(\.transcriptComparison) private var comparison

    var body: some View {
        Button("Compare with Previous") { comparison?.open(model) }
            .disabled(comparison == nil || !model.canCompareWithPrevious)
            .axLeaf("Menu.Transcript.CompareWithPrevious")
    }
}

/// The quiet line under the title while the transcript the last Transcribe Again replaced is kept.
struct PreviousTranscriptLine: View {
    @Environment(AppModel.self) private var model
    @Environment(TranscriptComparison.self) private var comparison: TranscriptComparison?

    var body: some View {
        if let stamp = model.openEntryPreviousTranscript {
            HStack(spacing: DS.Spacing.small) {
                Text(verbatim: Self.text(for: stamp))
                    .font(DS.Font.secondary)
                    .foregroundStyle(DS.Color.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                if let comparison {
                    Button("Compare with Previous") { comparison.open(model) }
                        .buttonStyle(.link)
                        .font(DS.Font.secondary)
                        .disabled(!model.canCompareWithPrevious)
                        .axLeaf("Transcript.Button.CompareWithPrevious")
                }
            }
            .padding(.bottom, DS.Spacing.small)
            .axLeaf("Transcript.Label.PreviousTranscript")
        }
    }

    nonisolated static func text(for stamp: PreviousTranscriptStamp, bundle: Bundle = .main) -> String {
        let model = AppModel.modelLabel(stamp.modelName)
        let day = AppFormat.day(stamp.transcribedAt)
        return String(localized: "Transcribed again. The previous transcript, made with \(model) on \(day), is kept.", bundle: bundle)
    }
}
