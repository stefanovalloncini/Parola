import SwiftUI
import ParolaCore

enum DictationHUDPhase: Equatable {
    case ready
    case listening
    case transcribing
    case downloading(Double)
    case preparing
    case failed(String)
    case copied(String)
    /// News that needs no action, like a model that finished downloading.
    case notice(String)
    case inserted
    /// Inserted as spoken because the clean-up failed; the note says why.
    case insertedUncleaned(String)
    case nothingHeard
    /// An edit by voice is running its instruction.
    case editing
    /// An edit replaced the selection; a note says what to look at in the new text.
    case edited(String?)
    /// A word the user fixed by hand joined the word list; the line names it.
    case learned(String)
    /// A question asked by voice, with its answer.
    case answer

    /// What the capsule says, and VoiceOver once, while a press waits for its model to load.
    static func preparingLine(bundle: Bundle = .main) -> String {
        String(localized: "Preparing the speech model…", bundle: bundle)
    }
}

enum DictationHUDClock {
    case running(since: Date)
    case fixed(String)
}

/// The dictation HUD's face in every style and state, drawn by the panel and by the Settings preview alike. It fills whatever frame it is given.
struct DictationHUDFace: View {
    let style: DictationIndicatorStyle
    let phase: DictationHUDPhase
    var words = ""
    /// Shown in the words' place while a take listens and has no words yet.
    var note: String?
    var modeName: String?
    /// The take listening is a question.
    var asks = false
    /// The language the take listening goes into, by name, when it is translated.
    var translatesInto: String?
    /// What `.answer` draws.
    var answer: DictationAnswerCard?
    var meter: LevelMeter?
    var samples: [Float]?
    var clock = DictationHUDClock.fixed("0:00")
    var opacity = 1.0
    var onStop: (() -> Void)?
    var onCancel: (() -> Void)?
    var onDismiss: (() -> Void)?
    var onShowHistory: (() -> Void)?
    var onTryAgain: (() -> Void)?
    var onCopy: (() -> Void)?
    var onCopyOriginal: (() -> Void)?
    var onUndo: (() -> Void)?
    var onDownloadAgain: (() -> Void)?
    var onShowMenu: (() -> Void)?
    /// How tall an outcome's row came out, for the panel to grow with a long reason; 0 once it is gone.
    var onOutcomeHeight: ((CGFloat) -> Void)?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var hoveringDot = false
    @State private var checkDrawn = false

    private enum Layout {
        case nearField
        case overlay
        case dot
    }

    private var isOutcome: Bool {
        switch phase {
        case .failed, .copied, .notice, .insertedUncleaned, .edited, .learned, .answer: true
        default: false
        }
    }

    private var layout: Layout {
        switch style {
        case .overlay: .overlay
        case .minimal: isOutcome || phase == .nothingHeard ? .nearField : .dot
        case .nearField, .notch, .hidden: .nearField
        }
    }

    private var isUncleaned: Bool {
        if case .insertedUncleaned = phase { true } else { false }
    }

    private var shownNote: String? { words.isEmpty && phase == .listening ? note : nil }
    private var hasWords: Bool { (!words.isEmpty || shownNote != nil) && layout != .dot && !isOutcome }
    private var isOverlay: Bool { layout == .overlay }
    private var controlSide: CGFloat { isOverlay ? DS.Floating.controlLarge : DS.Floating.control }
    private var rowHeight: CGFloat { isOverlay ? DS.Floating.overlayHeight : DS.Floating.capsuleHeight }
    private var cardWidth: CGFloat { DictationHUDPlacement.cardWidth(for: style) - 2 * DS.Spacing.tight }
    private var fade: Animation? { reduceMotion ? nil : .easeOut(duration: 0.15) }

    /// A capsule at the row's height and a card once the panel is taller, with no second shape to fade into.
    private var shape: AnyShape {
        layout == .dot
            ? AnyShape(Circle())
            : AnyShape(RoundedRectangle(cornerRadius: max(DS.Radius.floating, rowHeight / 2), style: .continuous))
    }

    var body: some View {
        content
            .clipShape(shape)
            .background {
                shape.fill(DS.Floating.pressFloor)
                    .glassEffect(.regular, in: shape)
                    .opacity(max(0.4, min(1, opacity)))
            }
            .overlay {
                if contrast == .increased { shape.stroke(.primary.opacity(0.5), lineWidth: 1) }
            }
    }

    @ViewBuilder
    private var content: some View {
        switch layout {
        case .dot: dot.frame(maxWidth: .infinity, maxHeight: .infinity)
        case .nearField, .overlay:
            Group {
                if phase == .answer {
                    // From the top, so the lines hold still while the panel grows for the next one.
                    outcomeCard(Alignment(horizontal: outcomeEdge.horizontal, vertical: .top)) { answer }.transition(.appearing)
                } else if isOutcome {
                    outcomeCard(outcomeEdge) { outcome }.transition(.appearing)
                } else {
                    take.transition(.appearing)
                }
            }
            .animation(fade, value: isOutcome)
        }
    }

    // MARK: - Rows

    /// The header keeps its place at the top while the panel grows and shrinks. The words come in under it at the card's width, so they don't wrap anew on the way.
    private var take: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
                .padding(.leading, leadingInset)
                .padding(.trailing, isOverlay ? 14 : DS.Spacing.snug)
                .frame(height: rowHeight)
            ZStack(alignment: .topLeading) {
                if hasWords {
                    Group { if isOverlay { overlayWords } else { nearFieldWords } }
                        .padding(.horizontal, leadingInset)
                        .frame(width: cardWidth)
                        .transition(.opacity)
                }
            }
            .animation(fade, value: hasWords)
        }
        .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: .topLeading)
    }

    private var leadingInset: CGFloat { isOverlay ? 18 : 14 }

    private var header: some View {
        HStack(spacing: 0) {
            indicator
            Text(verbatim: label)
                .font(DS.Font.bodyStrong)
                .foregroundStyle(hasWords || phase == .nothingHeard ? .secondary : .primary)
                .lineLimit(1)
                .accessibilityLabel(spokenLabel)
                .padding(.leading, DS.Spacing.small)
            if isOverlay, let modeName {
                styleLabel(modeName)
                    .padding(.leading, DS.Spacing.small)
            }
            Spacer(minLength: DS.Spacing.small)
            if isOverlay, showsClock { clockText.padding(.trailing, 10) }
            control
        }
    }

    @ViewBuilder
    private func styleLabel(_ name: String) -> some View {
        let pill = Text(verbatim: name)
            .font(DS.Font.caption)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .padding(.horizontal, DS.Spacing.small)
            .frame(height: 20)
            .background(Capsule().fill(DS.Palette.pillFill))
        if let onShowMenu {
            Button(action: onShowMenu) { pill }
                .buttonStyle(WashOverButtonStyle(tinted: false))
                .accessibilityHint(Text("Opens the dictation menu"))
                .axLeaf("HUD.Button.Style")
        } else {
            pill
        }
    }

    @ViewBuilder
    private var nearFieldWords: some View {
        if let shownNote {
            noteText(shownNote, font: DS.Font.caption)
        } else {
            Text(verbatim: words)
                .font(DS.Font.body)
                .foregroundStyle(.primary)
                .lineLimit(2)
                .truncationMode(.head)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func noteText(_ text: String, font: Font) -> some View {
        Text(verbatim: text)
            .font(font)
            .foregroundStyle(DS.Color.warningText)
            .lineLimit(3)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private var overlayWords: some View {
        if let shownNote {
            noteText(shownNote, font: DS.Font.transcriptCompact)
                .frame(height: 84, alignment: .topLeading)
        } else {
            OverlayTranscript(words: words)
        }
    }

    /// The side the panel keeps while it grows, so an outcome's text holds still.
    private var outcomeEdge: Alignment {
        switch style {
        case .nearField, .hidden: .leading
        case .overlay, .notch: .center
        case .minimal: .trailing
        }
    }

    private var outcome: some View {
        HStack(spacing: DS.Spacing.regular) {
            switch phase {
            case .copied:
                Image(systemName: "doc.on.clipboard")
                    .font(.system(size: 13))
                    .foregroundStyle(.primary)
                    .accessibilityHidden(true)
            case .notice:
                Image(systemName: "checkmark.circle")
                    .font(.system(size: 13))
                    .foregroundStyle(.primary)
                    .accessibilityHidden(true)
            case .insertedUncleaned, .edited:
                checkmark(size: 13)
            case .learned:
                Image(systemName: "text.book.closed")
                    .font(.system(size: 13))
                    .foregroundStyle(.primary)
                    .accessibilityHidden(true)
            default:
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 15))
                    .foregroundStyle(DS.Color.warningText)
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: DS.Spacing.regular) {
                    outcomeText.lineLimit(1)
                    Spacer(minLength: 0)
                    outcomeButton
                }
                VStack(alignment: .leading, spacing: DS.Spacing.tight) {
                    outcomeText.lineLimit(6)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    outcomeButton
                }
            }
            control
        }
    }

    /// Fixed at the card's width and as tall as it needs, which the panel follows.
    private func outcomeCard(_ edge: Alignment, @ViewBuilder _ content: () -> some View) -> some View {
        content()
            .padding(.horizontal, isOverlay ? DS.Spacing.medium : DS.Spacing.regular)
            .padding(.vertical, DS.Spacing.regular)
            .frame(width: cardWidth)
            .fixedSize(horizontal: false, vertical: true)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { onOutcomeHeight?($0) }
            .onDisappear { onOutcomeHeight?(0) }
            .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: edge)
    }

    private var outcomeText: some View {
        Text(verbatim: label)
            .font(DS.Font.bodyStrong)
            .foregroundStyle(isUncleaned ? AnyShapeStyle(DS.Color.warningText) : AnyShapeStyle(.primary))
    }

    @ViewBuilder
    private var outcomeButton: some View {
        if case .learned = phase, let onUndo {
            quietButton("Undo", id: "HUD.Button.UndoLearned", action: onUndo)
        } else if let onCopyOriginal {
            quietButton("Copy Original", id: "HUD.Button.CopyOriginal", action: onCopyOriginal)
        } else if let onDownloadAgain {
            quietButton("Download Again", id: "HUD.Button.DownloadAgain", action: onDownloadAgain)
        } else if let onTryAgain {
            quietButton("Try Again", id: "HUD.Button.TryAgain", action: onTryAgain)
        } else if let onShowHistory {
            quietButton("Show in History", id: "HUD.Button.ShowInHistory", action: onShowHistory)
        } else if let onCopy {
            quietButton("Copy", id: "HUD.Button.Copy", action: onCopy)
        }
    }

    private func quietButton(_ title: LocalizedStringKey, id: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .buttonStyle(.quiet)
            .font(DS.Font.caption.weight(.semibold))
            .foregroundStyle(DS.Color.accentInk)
            .axLeaf(id)
    }

    // MARK: - Indicator, label and clock

    @ViewBuilder
    private var indicator: some View {
        switch phase {
        case .listening, .ready:
            HStack(spacing: DS.Spacing.small) {
                RecDot(side: 6)
                meterView
            }
        case .transcribing, .preparing, .editing:
            DSSpinner(size: .small)
        case .downloading(let fraction):
            DSSpinner(fraction: fraction, size: .small)
        case .inserted:
            checkmark(size: 13)
        case .failed, .copied, .notice, .nothingHeard, .insertedUncleaned, .edited, .learned, .answer:
            EmptyView()
        }
    }

    private func checkmark(size: CGFloat) -> some View {
        Image(systemName: "checkmark")
            .font(.system(size: size, weight: .semibold))
            .foregroundStyle(DS.Color.accentInk)
            .symbolEffect(.drawOn, isActive: !checkDrawn && !reduceMotion)
            .onAppear { checkDrawn = true }
            .accessibilityHidden(true)
    }

    private var meterView: some View {
        let capacity = isOverlay ? 18 : 10
        let height: CGFloat = isOverlay ? 20 : 16
        return ZStack {
            Rectangle().fill(.primary.opacity(0.2)).frame(height: 1)
            if let samples {
                WaveformHistory(samples: samples, barWidth: 2, spacing: 1.5, maxHeight: height, idleHeight: 1, fill: .primary.opacity(0.7))
            } else {
                WaveformHistory(meter: meter, capacity: capacity, barWidth: 2, spacing: 1.5, maxHeight: height, idleHeight: 1, fill: .primary.opacity(0.7))
            }
        }
        .fixedSize()
        .accessibilityHidden(true)
    }

    private var spokenLabel: String {
        guard phase == .listening, let translatesInto else { return label }
        return String(localized: "Translates into \(translatesInto)")
    }

    private var label: String {
        switch phase {
        case .ready: String(localized: "Ready")
        case .listening: asks ? String(localized: "Question") : translatesInto.map { "→ \($0)" } ?? String(localized: "Listening")
        case .transcribing: String(localized: "Transcribing")
        case .downloading(let fraction): String(localized: "Downloading model \(Int((fraction * 100).rounded())) %")
        case .preparing: DictationHUDPhase.preparingLine()
        case .failed(let message), .copied(let message), .notice(let message): message.isEmpty ? String(localized: "Failed") : message
        case .insertedUncleaned(let note), .learned(let note): note
        case .inserted: String(localized: "Inserted")
        case .nothingHeard: String(localized: "Nothing heard")
        case .editing: String(localized: "Editing…")
        case .edited(let note): note ?? String(localized: "Edited")
        case .answer: ""
        }
    }

    private var showsClock: Bool {
        switch phase {
        case .listening, .transcribing: true
        default: false
        }
    }

    @ViewBuilder
    private var clockText: some View {
        switch clock {
        case .running(let start):
            TimelineView(.periodic(from: start, by: 1)) { context in
                Text(verbatim: AppFormat.elapsed(context.date.timeIntervalSince(start)))
            }
            .font(DS.Font.takeTimerCompact)
            .foregroundStyle(.secondary)
        case .fixed(let text):
            Text(verbatim: text)
                .font(DS.Font.takeTimerCompact)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - Controls

    @ViewBuilder
    private var control: some View {
        switch phase {
        case .listening:
            if let onStop { circle("stop.fill", size: 10, weight: .bold, label: "Stop dictation", id: "HUD.Button.Stop", action: onStop) }
        case .transcribing:
            if let onCancel { circle("xmark", size: 11, weight: .semibold, label: "Cancel transcription", id: "HUD.Button.Cancel", action: onCancel) }
        case .editing:
            if let onCancel { circle("xmark", size: 11, weight: .semibold, label: "Cancel edit", id: "HUD.Button.CancelEdit", action: onCancel) }
        case .failed, .copied, .notice:
            if let onDismiss { circle("xmark", size: 11, weight: .semibold, label: "Dismiss", id: "HUD.Button.Dismiss", action: onDismiss) }
        case .downloading:
            if let onCancel { circle("xmark", size: 11, weight: .semibold, label: "Cancel download", id: "HUD.Button.CancelDownload", action: onCancel) }
        case .preparing:
            if let onCancel { circle("xmark", size: 11, weight: .semibold, label: "Cancel dictation", id: "HUD.Button.CancelPreparing", action: onCancel) }
        case .ready, .inserted, .nothingHeard, .insertedUncleaned, .edited, .learned, .answer:
            EmptyView()
        }
    }

    private func circle(_ symbol: String, size: CGFloat, weight: Font.Weight, label: LocalizedStringKey, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size, weight: weight))
                .foregroundStyle(.primary)
                .frame(width: controlSide, height: controlSide)
        }
        .buttonStyle(HUDCircleStyle())
        .help(label)
        .accessibilityLabel(label)
        .axLeaf(id)
    }

    // MARK: - The minimal dot

    @ViewBuilder
    private var dot: some View {
        if let onStop, phase == .listening {
            Button(action: onStop) { dotFace(stops: hoveringDot) }
                .buttonStyle(.plain)
                .onHover { hoveringDot = $0 }
                .help("Stop dictation")
                .accessibilityLabel("Stop dictation")
                .axLeaf("HUD.Button.Stop")
        } else {
            dotFace(stops: false)
        }
    }

    private func dotFace(stops: Bool) -> some View {
        ZStack {
            switch phase {
            case .transcribing, .preparing, .editing:
                DSSpinner(size: .mini)
            case .downloading(let fraction):
                DSSpinner(fraction: fraction, size: .mini)
            case .inserted:
                checkmark(size: 13)
            default:
                ring
                Image(systemName: stops ? "stop.fill" : asks ? "questionmark" : translatesInto != nil ? DS.Symbol.translation : "mic.fill")
                    .font(.system(size: stops ? 11 : 13, weight: stops ? .bold : .semibold))
                    .foregroundStyle(.primary)
                    .contentTransition(.symbolEffect(.replace))
            }
        }
        .contentShape(Circle())
    }

    @ViewBuilder
    private var ring: some View {
        if phase == .listening {
            if reduceMotion || (meter == nil && samples == nil) {
                levelRing(1)
            } else if meter != nil {
                LevelMeterReading(meter: meter) { levelRing(0.35 + 0.65 * Double($0)) }
            } else {
                levelRing(0.7)
            }
        }
    }

    private func levelRing(_ strength: Double) -> some View {
        Circle()
            .stroke(DS.Color.recordingFill, lineWidth: 2)
            .padding(1.5)
            .opacity(strength)
    }
}

/// The overlay's words, kept at their newest line. The top edge fades only once lines have scrolled under it.
private struct OverlayTranscript: View {
    let words: String

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isScrolled = false

    private static let height: CGFloat = 84
    private let tailAnchor = "dictation.words.tail"

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: false) {
                Text(verbatim: words)
                    .font(DS.Font.transcriptCompact)
                    .lineSpacing(DS.Spacing.transcriptLeadingCompact)
                    .foregroundStyle(.primary)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .id(tailAnchor)
            }
            .frame(height: Self.height)
            .mask(topFade)
            .onScrollGeometryChange(for: Bool.self) { $0.contentOffset.y > 0.5 } action: { _, scrolled in
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.15)) { isScrolled = scrolled }
            }
            .onChange(of: words) {
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.15)) { proxy.scrollTo(tailAnchor, anchor: .bottom) }
            }
        }
    }

    private var topFade: some View {
        LinearGradient(
            stops: [
                .init(color: .black.opacity(isScrolled ? 0 : 1), location: 0),
                .init(color: .black, location: DS.Floating.liveFade / Self.height),
            ],
            startPoint: .top,
            endPoint: .bottom
        )
    }
}

private extension AnyTransition {
    /// Fades in over nothing: what it replaces is gone at once, so no two headers show together.
    static var appearing: AnyTransition { .asymmetric(insertion: .opacity, removal: .identity) }
}

private struct HUDCircleStyle: ButtonStyle {
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(Circle().fill(hovering ? DS.Palette.pillFillHover : DS.Palette.pillFill))
            .opacity(configuration.isPressed ? 0.85 : 1)
            .contentShape(Circle())
            .onHover { hovering = $0 }
    }
}
