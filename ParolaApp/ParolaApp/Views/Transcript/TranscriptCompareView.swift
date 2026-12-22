import SwiftUI
import ParolaCore

/// Compare with Previous, in place of the transcript: the changed stretches with a few words around them, the two
/// transcripts side by side when the column has room for both and in one line of struck and tinted words when it hasn't.
struct TranscriptCompareView: View {
    let comparison: TranscriptComparison

    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var width: CGFloat = 0

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                TranscriptCompareColumn(comparison: comparison, width: width)
            }
            .headerBandPage()
            .headerBandSource()
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            .onChange(of: comparison.focusedChange) { _, _ in
                guard let id = comparison.focusedExcerptID else { return }
                withAnimation(DS.Motion.follow(reduceMotion: reduceMotion)) { proxy.scrollTo(id, anchor: .center) }
            }
        }
        .onChange(of: model.transcriptPaneMode) { _, _ in comparison.close() }
        .onChange(of: model.retranscribeRequest != nil) { _, running in if running { comparison.close() } }
        .onChange(of: model.openEntryPreviousTranscript == nil) { _, gone in if gone, !comparison.isKeeping { comparison.close() } }
        .alert(
            "Keep the previous transcript?",
            isPresented: Binding(get: { comparison.losses != nil }, set: { if !$0 { comparison.losses = nil } }),
            presenting: comparison.losses
        ) { _ in
            Button("Keep Previous Transcript", role: .destructive) { comparison.keep(.previous, model: model, confirmed: true) }
            Button("Cancel", role: .cancel) {}
        } message: { losses in
            Text("Deleted with the newer transcript: \(losses.map(\.name).formatted(.list(type: .and))).")
        }
        .axBranch("Compare")
    }
}

/// The comparison's reading column at `width`: two columns when both fit beside each other, one otherwise.
struct TranscriptCompareColumn: View {
    let comparison: TranscriptComparison
    let width: CGFloat

    @Environment(AppModel.self) private var model
    @Environment(\.transcriptTextStep) private var textStep
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let layout = ReadingLayout(step: textStep, sideBySide: true, available: width > 0 ? width - 2 * DS.Spacing.large : .infinity)
        let paint = CompareTextPaint(increasedContrast: contrast == .increased)
        LazyVStack(alignment: .leading, spacing: 0) {
            CompareHeader(comparison: comparison, pairColumn: layout.pairColumn, paint: paint)
            content(pairColumn: layout.pairColumn, paint: paint)
        }
        .frame(maxWidth: layout.width, alignment: .leading)
        .padding(.horizontal, DS.Spacing.large)
        .padding(.bottom, DS.Spacing.large)
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder
    private func content(pairColumn: CGFloat?, paint: CompareTextPaint) -> some View {
        if let diff = comparison.diff {
            if diff.changes.isEmpty {
                Text("No changes")
                    .font(DS.Font.heading)
                    .foregroundStyle(DS.Color.secondaryText)
                    .padding(.vertical, DS.Spacing.large)
                    .axLeaf("Compare.Label.NoChanges")
            }
            ForEach(comparison.excerpts) { excerpt in
                CompareExcerptRow(
                    excerpt: excerpt, diff: diff, pairColumn: pairColumn, paint: paint,
                    isFocused: comparison.focusedChange.map { excerpt.changes.contains($0) } ?? false,
                    playable: model.player != nil
                ) {
                    if !excerpt.changes.isEmpty { comparison.focus(excerpt.changes.lowerBound) }
                    if model.player != nil { model.seekTo(seconds: excerpt.start) }
                }
                .id(excerpt.id)
                if !comparison.showsAll, excerpt.id != comparison.excerpts.last?.id {
                    Divider()
                }
            }
        } else {
            ProgressView()
                .controlSize(.small)
                .padding(.vertical, DS.Spacing.large)
                .frame(maxWidth: .infinity)
        }
    }
}

/// The title, the count, the switches, and one head per side with its Keep This One.
private struct CompareHeader: View {
    @Bindable var comparison: TranscriptComparison
    let pairColumn: CGFloat?
    let paint: CompareTextPaint

    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: DS.Spacing.tight) {
                Text("Compare with Previous")
                    .font(DS.Font.display)
                    .tracking(DS.Tracking.display)
                    .foregroundStyle(DS.Color.primaryText)
                    .accessibilityAddTraits(.isHeader)
                Text(verbatim: meta)
                    .font(DS.Font.secondary)
                    .monospacedDigit()
                    .foregroundStyle(DS.Color.secondaryText)
                    .axLeaf("Compare.Label.Count")
            }
            .padding(.top, DS.Layout.transcriptTop)
            controls
                .padding(.top, DS.Spacing.medium)
            sides
                .padding(.top, DS.Spacing.large)
                .padding(.bottom, DS.Spacing.regular)
            Divider()
        }
    }

    private var meta: String {
        let title = model.selectedEntryID == nil ? nil : model.transcriptHeaderTitle
        let count = comparison.diff.map { CompareCopy.changes($0.changes.count) }
        return [title, count].compactMap { $0 }.joined(separator: " · ")
    }

    private var controls: some View {
        HStack(spacing: DS.Spacing.medium) {
            Toggle("Show All", isOn: $comparison.showsAll)
                .axLeaf("Compare.Toggle.ShowAll")
            Toggle("Ignore Punctuation and Case", isOn: $comparison.ignoresPunctuationAndCase)
                .axLeaf("Compare.Toggle.IgnorePunctuation")
            Spacer(minLength: DS.Spacing.small)
            Button { comparison.step(forward: false) } label: {
                Image(systemName: "chevron.up")
            }
            .keyboardShortcut(.upArrow, modifiers: .command)
            .disabled(!comparison.canStep(forward: false))
            .help(String(localized: "Previous Change") + " (⌘↑)")
            .accessibilityLabel("Previous Change")
            .axLeaf("Compare.Button.PreviousChange")
            Button { comparison.step(forward: true) } label: {
                Image(systemName: "chevron.down")
            }
            .keyboardShortcut(.downArrow, modifiers: .command)
            .disabled(!comparison.canStep(forward: true))
            .help(String(localized: "Next Change") + " (⌘↓)")
            .accessibilityLabel("Next Change")
            .axLeaf("Compare.Button.NextChange")
            Button("Done") { comparison.close() }
                .keyboardShortcut(.cancelAction)
                .axLeaf("Compare.Button.Done")
        }
        .toggleStyle(.checkbox)
        .controlSize(.small)
        .font(DS.Font.secondary)
    }

    @ViewBuilder
    private var sides: some View {
        if let pair = comparison.pair {
            if let pairColumn {
                HStack(alignment: .top, spacing: DS.Layout.readingPairGutter) {
                    head(.previous, version: pair.previous)
                        .frame(width: pairColumn, alignment: .leading)
                    head(.current, version: pair.current)
                        .frame(width: pairColumn, alignment: .leading)
                }
            } else {
                VStack(alignment: .leading, spacing: DS.Spacing.regular) {
                    row(.previous, version: pair.previous)
                    row(.current, version: pair.current)
                }
            }
        }
    }

    /// One column: each side on a row of its own, its Keep This One at the trailing edge.
    private func row(_ side: TranscriptComparison.Side, version: TranscriptVersion) -> some View {
        HStack(alignment: .center, spacing: DS.Spacing.medium) {
            VStack(alignment: .leading, spacing: DS.Spacing.tight) {
                legend(side)
                versionLine(version)
            }
            Spacer(minLength: DS.Spacing.small)
            keepButton(side)
        }
    }

    private func head(_ side: TranscriptComparison.Side, version: TranscriptVersion) -> some View {
        VStack(alignment: .leading, spacing: DS.Spacing.snug) {
            legend(side)
            versionLine(version)
            keepButton(side)
                .padding(.top, DS.Spacing.tight)
        }
    }

    private func legend(_ side: TranscriptComparison.Side) -> some View {
        Text(CompareText.legend(side, inline: pairColumn == nil, paint: paint))
            .font(DS.Font.sectionHeader)
            .foregroundStyle(DS.Color.primaryText)
            .accessibilityAddTraits(.isHeader)
    }

    private func versionLine(_ version: TranscriptVersion) -> some View {
        Text(verbatim: CompareCopy.versionLine(version))
            .font(DS.Font.secondary)
            .foregroundStyle(DS.Color.secondaryText)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func keepButton(_ side: TranscriptComparison.Side) -> some View {
        Button("Keep This One") { comparison.keep(side, model: model) }
            .buttonStyle(DSPillButtonStyle(kind: .secondary, size: .compact))
            .disabled(comparison.isKeeping || comparison.diff == nil)
            .accessibilityLabel(side == .previous ? Text("Keep Previous Transcript") : Text("Keep Current Transcript"))
            .axLeaf(side == .previous ? "Compare.Button.KeepPrevious" : "Compare.Button.KeepCurrent")
    }
}

/// One stretch of the comparison; a click plays the audio from its first word.
private struct CompareExcerptRow: View {
    let excerpt: TranscriptDiff.Excerpt
    let diff: TranscriptDiff
    let pairColumn: CGFloat?
    let paint: CompareTextPaint
    let isFocused: Bool
    let playable: Bool
    let play: () -> Void

    @Environment(\.transcriptTextStep) private var textStep
    @Environment(\.serifTranscript) private var serif
    @State private var hovering = false

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.tight) {
            Text(verbatim: Timecode.format(excerpt.start))
                .font(DS.Font.transcriptTimestamp(step: textStep, monospaced: true))
                .foregroundStyle(hovering && playable ? DS.Color.primaryText : DS.Color.secondaryText)
            if let pairColumn {
                HStack(alignment: .top, spacing: DS.Layout.readingPairGutter) {
                    words(CompareText.side(.previous, of: excerpt, in: diff, paint: paint))
                        .frame(width: pairColumn, alignment: .leading)
                    words(CompareText.side(.current, of: excerpt, in: diff, paint: paint))
                        .frame(width: pairColumn, alignment: .leading)
                }
                .overlay { PairDivider() }
            } else {
                words(CompareText.inline(excerpt, in: diff, paint: paint))
            }
        }
        .padding(.vertical, DS.Spacing.regular)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .background {
            RoundedRectangle(cornerRadius: DS.Radius.small, style: .continuous)
                .fill(hovering && playable ? DS.Palette.surfaceHover : .clear)
                .padding(.horizontal, -DS.Spacing.small)
        }
        .overlay(alignment: .leading) {
            if isFocused {
                Capsule()
                    .fill(DS.Color.accentFill)
                    .frame(width: 3)
                    .padding(.vertical, DS.Spacing.regular)
                    .offset(x: -DS.Layout.nowBarGap - 3)
                    .accessibilityHidden(true)
            }
        }
        .onHover { hovering = $0 }
        .onTapGesture(perform: play)
        .help(playable ? Text("Play from here") : Text(verbatim: ""))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: CompareCopy.spoken(excerpt, in: diff)))
        .accessibilityAddTraits(isFocused ? .isSelected : [])
        .accessibilityAction(named: Text("Play from here"), play)
        .axLeaf("Compare.Excerpt")
    }

    private func words(_ text: AttributedString) -> some View {
        Text(text)
            .font(DS.Font.transcript(step: textStep, serif: serif))
            .lineSpacing(textStep.leading)
            .foregroundStyle(DS.Color.primaryText)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// How removed and added words are marked: the danger tint and the accent's, and in one line a strike through what went,
/// so the two colours never have to be told apart. Increase Contrast deepens both and underlines them.
struct CompareTextPaint {
    let increasedContrast: Bool

    @MainActor var removedWash: Color { DS.Color.danger.opacity(increasedContrast ? 0.28 : 0.16) }
    @MainActor var addedWash: Color { DS.Color.accent.opacity(increasedContrast ? 0.4 : 0.22) }
    @MainActor var removedInk: Color { increasedContrast ? DS.Color.primaryText : DS.Color.secondaryText }
}

enum CompareText {
    private enum Mark {
        case plain, removed, struck, added
    }

    /// One side of an excerpt: its own words, the changed ones washed.
    @MainActor
    static func side(
        _ side: TranscriptComparison.Side, of excerpt: TranscriptDiff.Excerpt, in diff: TranscriptDiff, paint: CompareTextPaint
    ) -> AttributedString {
        var pieces: [(String, Mark)] = []
        for run in excerpt.runs {
            switch run {
            case .same(let p, let c):
                pieces.append((text(side == .previous ? diff.previous : diff.current, side == .previous ? p : c), .plain))
            case .change(let id):
                let change = diff.changes[id]
                let words = side == .previous ? text(diff.previous, change.previous) : text(diff.current, change.current)
                pieces.append((words, side == .previous ? .removed : .added))
            }
        }
        return styled(pieces, excerpt: excerpt, paint: paint)
    }

    /// The excerpt in one line: what went struck through, what came in washed after it.
    @MainActor
    static func inline(_ excerpt: TranscriptDiff.Excerpt, in diff: TranscriptDiff, paint: CompareTextPaint) -> AttributedString {
        var pieces: [(String, Mark)] = []
        for run in excerpt.runs {
            switch run {
            case .same(_, let c):
                pieces.append((text(diff.current, c), .plain))
            case .change(let id):
                let change = diff.changes[id]
                pieces.append((text(diff.previous, change.previous), .struck))
                pieces.append((text(diff.current, change.current), .added))
            }
        }
        return styled(pieces, excerpt: excerpt, paint: paint)
    }

    /// The side's name, marked as its words are, so the heads double as the key.
    @MainActor
    static func legend(_ side: TranscriptComparison.Side, inline: Bool, paint: CompareTextPaint) -> AttributedString {
        let name = side == .previous ? String(localized: "Previous") : String(localized: "Current")
        let mark: Mark = side == .previous ? (inline ? .struck : .removed) : .added
        var text = AttributedString(name)
        apply(mark, to: &text, paint: paint)
        return text
    }

    static func text(_ words: [TranscriptDiff.Word], _ range: Range<Int>) -> String {
        range.map { words[$0].text }.joined(separator: " ")
    }

    @MainActor
    private static func styled(_ pieces: [(String, Mark)], excerpt: TranscriptDiff.Excerpt, paint: CompareTextPaint) -> AttributedString {
        var result = AttributedString()
        if excerpt.leadsIn { result += elision("… ") }
        var first = true
        for (words, mark) in pieces where !words.isEmpty {
            if !first { result += AttributedString(" ") }
            first = false
            var piece = AttributedString(words)
            apply(mark, to: &piece, paint: paint)
            result += piece
        }
        if excerpt.trailsOff { result += elision(" …") }
        return result
    }

    @MainActor
    private static func apply(_ mark: Mark, to text: inout AttributedString, paint: CompareTextPaint) {
        switch mark {
        case .plain:
            return
        case .removed:
            text.backgroundColor = paint.removedWash
        case .struck:
            text.backgroundColor = paint.removedWash
            text.foregroundColor = paint.removedInk
            text.strikethroughStyle = .single
        case .added:
            text.backgroundColor = paint.addedWash
        }
        if paint.increasedContrast, mark != .struck { text.underlineStyle = .single }
    }

    @MainActor
    private static func elision(_ text: String) -> AttributedString {
        var elision = AttributedString(text)
        elision.foregroundColor = DS.Color.secondaryText
        return elision
    }
}

enum CompareCopy {
    static func changes(_ count: Int, bundle: Bundle = .main) -> String {
        count == 0 ? String(localized: "No changes", bundle: bundle) : String(localized: "\(count) changes", bundle: bundle)
    }

    /// "Whisper Small · English · 3 Dec 2026, 10:04".
    static func versionLine(_ version: TranscriptVersion) -> String {
        [AppModel.modelLabel(version.modelName), LanguageDisplay.name(for: version.language), AppFormat.dateAndTime(version.transcribedAt)]
            .compactMap { $0 }
            .filter { !$0.isEmpty }
            .joined(separator: " · ")
    }

    /// What VoiceOver reads for an excerpt: when, then each side's words.
    static func spoken(_ excerpt: TranscriptDiff.Excerpt, in diff: TranscriptDiff, bundle: Bundle = .main) -> String {
        var previous: [String] = []
        var current: [String] = []
        for run in excerpt.runs {
            switch run {
            case .same(let p, let c):
                previous.append(CompareText.text(diff.previous, p))
                current.append(CompareText.text(diff.current, c))
            case .change(let id):
                previous.append(CompareText.text(diff.previous, diff.changes[id].previous))
                current.append(CompareText.text(diff.current, diff.changes[id].current))
            }
        }
        let time = Timecode.format(excerpt.start)
        let before = previous.filter { !$0.isEmpty }.joined(separator: " ")
        let after = current.filter { !$0.isEmpty }.joined(separator: " ")
        return String(localized: "\(time). Previous: \(before). Current: \(after).", bundle: bundle)
    }
}
