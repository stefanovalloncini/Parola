import SwiftUI
import ParolaCore

struct LiveParagraph: Identifiable, Equatable {
    let id: Int
    let speaker: String?
    var text: String
    var start: Double = 0
}

/// A speaker's name inside a settled string, set apart in the speaker's colour.
struct LiveNameRun: Equatable {
    var range: NSRange
    var color: Color
    /// Opens the naming popover when the name is clicked.
    var link: URL?
}

enum LiveTurns {
    static let separator = "\u{2003}"

    /// The lines of the newest segments with each turn's name in front, and where those names sit.
    static func styled(
        _ segments: [TranscriptSegment], recent: Int, linksNames: Bool = false, colorOf: (String) -> Color
    ) -> (text: String, names: [LiveNameRun]) {
        var text = ""
        var names: [LiveNameRun] = []
        for paragraph in LiveParagraphs.make(from: Array(segments.suffix(recent))) {
            if !text.isEmpty { text += "\n" }
            if let speaker = paragraph.speaker {
                names.append(LiveNameRun(
                    range: NSRange(location: text.utf16.count, length: speaker.utf16.count), color: colorOf(speaker),
                    link: linksNames && AppModel.canNameLiveSpeaker(speaker) ? nameLink(for: speaker) : nil
                ))
                text += speaker + separator
            }
            text += paragraph.text
        }
        return (text, names)
    }

    private static let nameScheme = "parola-live-speaker"

    static func nameLink(for speaker: String) -> URL? {
        var components = URLComponents()
        components.scheme = nameScheme
        components.host = "name"
        components.queryItems = [URLQueryItem(name: "speaker", value: speaker)]
        return components.url
    }

    /// The speakers the names link to, once each in the order they show.
    static func linkedSpeakers(_ names: [LiveNameRun]) -> [String] {
        var seen = Set<String>()
        return names.compactMap { $0.link.flatMap(speaker(fromLink:)) }.filter { seen.insert($0).inserted }
    }

    static func speaker(fromLink url: URL) -> String? {
        guard url.scheme == nameScheme else { return nil }
        return URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "speaker" }?.value
    }

    /// Each label's colour, over the labels in the order they first appear; your label wears your person's colour so nothing recolours at the landing.
    @MainActor
    static func colors(for segments: [TranscriptSegment], in model: AppModel) -> (String) -> Color {
        var order: [String] = []
        for segment in segments {
            guard let label = SegmentCard.speakerLabel(for: segment.speaker), !order.contains(label) else { continue }
            order.append(label)
        }
        let assigned = model.peopleController.mePerson.map { [$0.name: $0.colorIndex] } ?? [:]
        let indices = SpeakerColorSlots.indices(labels: order, assigned: assigned)
        return { DS.speakerColor(for: $0, colorIndex: indices[$0]) }
    }
}

enum LiveParagraphs {
    /// The finished transcript's rule: a pause or a new speaker opens a paragraph.
    static func make(from segments: [TranscriptSegment]) -> [LiveParagraph] {
        var paragraphs: [LiveParagraph] = []
        var lastEnd: Double?
        for segment in segments {
            let body = segment.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !body.isEmpty else { continue }
            let speaker = SegmentCard.speakerLabel(for: segment.speaker)
            let speakerChanged = paragraphs.last.map { $0.speaker != speaker } ?? true
            let pause = TranscriptParagraphs.breaksParagraph(after: lastEnd, start: segment.start)
            lastEnd = segment.end
            if paragraphs.isEmpty || pause || speakerChanged {
                paragraphs.append(LiveParagraph(id: segment.id, speaker: speaker, text: body, start: Double(segment.start)))
            } else {
                let last = paragraphs[paragraphs.count - 1].text
                paragraphs[paragraphs.count - 1].text += ScriptSpacing.separator(between: last, and: body) + body
            }
        }
        return paragraphs
    }
}

/// The Stage's teleprompter for a live take: the newest three or four lines in 24 pt, older ones fading out at the top.
struct StageLiveText: View {
    /// Off while the Stage is out of sight, so the caret stops blinking.
    let isOnScreen: Bool
    @Environment(AppModel.self) private var model
    @State private var naming: Naming?

    private struct Naming: Equatable {
        let speaker: String
        let takeID: Int
    }

    static let visibleLines = 4
    static let width: CGFloat = 720
    static let height: CGFloat = 156
    static let minHeight: CGFloat = 36
    static let lineSpacing: CGFloat = 7
    private static let recentSegments = 16

    var body: some View {
        let names = Self.namesSpeakers(model.recording)
        let styled = LiveTurns.styled(
            model.liveSegments, recent: Self.recentSegments, linksNames: names,
            colorOf: LiveTurns.colors(for: model.liveSegments, in: model)
        )
        StageTeleprompter(
            settled: styled.text,
            names: styled.names,
            partial: model.livePartialText,
            quietLine: Self.quietLine(for: model.recording),
            // The model's take, not the page's: a Stage on its way out keeps the take it was given, which is never over.
            isLive: model.takeIsRunning,
            caretBlinks: Self.caretBlinks(isOnScreen: isOnScreen, take: model.recording)
        )
        .environment(\.openURL, OpenURLAction { url in
            guard let speaker = LiveTurns.speaker(fromLink: url) else { return .systemAction }
            startNaming(speaker)
            return .handled
        })
        .accessibilityActions {
            if names {
                ForEach(LiveTurns.linkedSpeakers(styled.names), id: \.self) { speaker in
                    Button("Name \(speaker)") { startNaming(speaker) }
                }
            }
        }
        .popover(isPresented: Binding(get: { naming != nil }, set: { if !$0 { naming = nil } }), arrowEdge: .top) {
            if let naming { AssignSpeakerPopover(liveLabel: naming.speaker, takeID: naming.takeID) }
        }
    }

    /// Names act as links only on a meeting take that shows live text, the one kind whose speakers can be named.
    nonisolated static func namesSpeakers(_ take: RecordingSession?) -> Bool {
        take?.hasLiveText == true
    }

    private func startNaming(_ speaker: String) {
        guard let take = model.liveMeeting?.takeID, AppModel.canNameLiveSpeaker(speaker) else { return }
        naming = Naming(speaker: speaker, takeID: take)
    }

    static func quietLine(for take: RecordingSession?) -> LocalizedStringKey {
        if take?.liveTextNote == .loading { return LiveTranscriptPanelView.loadingLine }
        return take?.hasLiveText == true ? "Words appear here as people speak" : "Your transcript appears here as you speak"
    }

    /// Only while words can come in and someone can see them: paused, the caret holds still and the text doesn't redraw.
    nonisolated static func caretBlinks(isOnScreen: Bool, take: RecordingSession?) -> Bool {
        isOnScreen && take?.state == .recording
    }

    /// The newest segments, broken where the finished transcript will break them, so nothing reflows when the take lands.
    static func settledText(_ segments: [TranscriptSegment]) -> String {
        LiveParagraphs.make(from: Array(segments.suffix(recentSegments)))
            .map(\.text)
            .joined(separator: "\n")
    }
}

/// What a live take says under its words once its session has stopped; nothing while it runs.
struct StageLiveNote: View {
    let note: RecordingSession.LiveTextNote?
    var download: RecordingSession.ModelDownload?

    var body: some View {
        if note == .stopped {
            Text("Live text stopped.")
                .font(DS.Font.secondary)
                .foregroundStyle(DS.Color.secondaryText)
        } else if let download {
            Text(Self.downloadText(download))
                .font(DS.Font.secondary)
                .foregroundStyle(DS.Color.secondaryText)
        }
    }

    /// "Downloading Whisper Turbo · 42%. The full transcript comes when you stop."
    static func downloadText(_ download: RecordingSession.ModelDownload, bundle: Bundle = .main) -> String {
        let model = ModelPickerView.shortLabel(for: AppModel.modelLabel(download.name))
        return String(localized: "Downloading \(model)", bundle: bundle) + " · " + AppFormat.percent(download.fraction)
            + ". " + String(localized: "The full transcript comes when you stop.", bundle: bundle)
    }
}

/// The same teleprompter for a stopped take, reading the words its run sends back as it works through the file.
struct StageTakeText: View {
    let isOnScreen: Bool
    @Environment(AppModel.self) private var model

    /// The most of the run's text laid out, in UTF-8 bytes; the cut's step and its reach for a space leave over half of it, more than the column's four lines.
    nonisolated static let recentBytes = 900
    /// The cut moves from the front only in steps this long, so new words never re-break the lines already on screen.
    nonisolated static let cutStep = 300
    /// How far past a step the cut looks for a space; text with none that close, like Japanese, is cut between characters.
    nonisolated static let wordReach = 64

    var body: some View {
        StageTeleprompter(
            settled: Self.shown(model.takePartialText),
            partial: "",
            quietLine: Self.quietLine(streamsPartials: model.activeEngineStreamsPartials),
            isLive: model.takeTranscription != nil,
            caretBlinks: isOnScreen
        )
    }

    /// An engine that sends no words until it is done, like Parakeet, never promises them sooner.
    nonisolated static func quietLine(streamsPartials: Bool) -> LocalizedStringKey {
        streamsPartials ? "Transcript appears here as it comes in" : "Transcript appears when it's done"
    }

    /// The run hands back everything it has read so far; its newest stretch is found by byte offset, so hours of it cost no more than that stretch.
    nonisolated static func shown(_ text: String) -> String {
        let bytes = text.utf8
        let excess = bytes.count - recentBytes
        guard excess > 0 else { return text }
        var start = bytes.index(bytes.startIndex, offsetBy: (excess / cutStep + 1) * cutStep)
        if !isSpace(bytes[bytes.index(before: start)]) {
            let reach = bytes.index(start, offsetBy: wordReach, limitedBy: bytes.endIndex) ?? bytes.endIndex
            if let space = bytes[start..<reach].firstIndex(where: isSpace) { start = space }
        }
        while start < bytes.endIndex, isSpace(bytes[start]) { start = bytes.index(after: start) }
        while String.Index(start, within: text) == nil { start = bytes.index(after: start) }
        return String(text[start...])
    }

    private nonisolated static func isSpace(_ byte: UInt8) -> Bool {
        byte == 0x20 || byte == 0x0A || byte == 0x09 || byte == 0x0D
    }
}

/// Settled words, the unsettled tail and a caret, clipped to the newest lines with the older ones fading at the top.
struct StageTeleprompter: View {
    let settled: String
    var names: [LiveNameRun] = []
    let partial: String
    let quietLine: LocalizedStringKey
    /// While more words can come; after that the last ones stay rather than the quiet line.
    var isLive = true
    /// Off while the page is out of sight, or the take can't add words, so the text isn't redrawn for the caret.
    let caretBlinks: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.serifTranscript) private var serif
    @State private var drawn = DrawnWords()

    private static let fade: CGFloat = 40

    struct Words: Equatable {
        let settled: String
        let partial: String
        var names: [LiveNameRun] = []
        var isEmpty: Bool { settled.isEmpty && partial.isEmpty }
    }

    /// The words on screen: the ones coming in, or once nothing more can come, the last that did; nil leaves room for the quiet line or nothing.
    nonisolated static func shown(_ now: Words, last: Words?, isLive: Bool) -> Words? {
        if !now.isEmpty { return now }
        return isLive ? nil : last
    }

    /// The words last drawn, noted as they are drawn: a copy kept by `onChange` can miss the newest when words come in faster than frames.
    @MainActor
    final class DrawnWords {
        private(set) var last: Words?

        func draw(_ words: Words?) -> Words? {
            if let words { last = words }
            return words
        }
    }

    var body: some View {
        let words = drawn.draw(Self.shown(Words(settled: settled, partial: partial, names: names), last: drawn.last, isLive: isLive))
        Group {
            if let words {
                LiveTail(
                    settled: words.settled,
                    partial: words.partial,
                    names: words.names,
                    font: DS.Font.liveTranscriptStage(serif: serif),
                    lineSpacing: StageLiveText.lineSpacing,
                    blinks: caretBlinks
                )
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: StageLiveText.width)
                // Both bounds, or a frame with only a maximum grows to the text's full height and nothing gets clipped.
                .frame(maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: .bottom)
                .animation(reduceMotion ? nil : DS.Motion.transcriptFollow, value: words.settled.count + words.partial.count)
                .clipped()
                .mask { topFade }
            } else if isLive {
                LiveQuietLine(text: quietLine)
            }
        }
        .padding(.horizontal, DS.Spacing.large)
    }

    @ViewBuilder
    private var topFade: some View {
        if reduceTransparency {
            Color.black
        } else {
            GeometryReader { proxy in
                VStack(spacing: 0) {
                    LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom)
                        .frame(height: min(Self.fade, proxy.size.height / 2))
                    Color.black
                }
            }
        }
    }
}

/// Settled words in the primary ink, the unsettled tail in a grey that still clears 4.5:1, then the caret.
struct LiveTail: View {
    let settled: String
    let partial: String
    var names: [LiveNameRun] = []
    let font: Font
    let lineSpacing: CGFloat
    var blinks = true

    var body: some View {
        Text("\(Text(Self.attributed(settled: settled, partial: partial, names: names, nameFont: font.weight(.semibold))))\(LiveCaret.placeholder)")
            .font(font)
            .lineSpacing(lineSpacing)
            .contentTransition(.identity)
            .accessibilityLabel(settled + ScriptSpacing.separator(between: settled, and: partial) + partial)
            .liveCaret(font: font, blinks: blinks)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    static func attributed(settled: String, partial: String, names: [LiveNameRun] = [], nameFont: Font? = nil) -> AttributedString {
        var text = AttributedString()
        let ns = settled as NSString
        var cursor = 0
        for run in names.sorted(by: { $0.range.location < $1.range.location }) where run.range.location >= cursor {
            text.append(Self.body(ns.substring(with: NSRange(location: cursor, length: run.range.location - cursor))))
            var name = AttributedString(ns.substring(with: run.range))
            name.foregroundColor = run.color
            name.link = run.link
            if let nameFont { name.font = nameFont }
            text.append(name)
            cursor = NSMaxRange(run.range)
        }
        text.append(Self.body(ns.substring(from: cursor)))
        text.append(Self.body(ScriptSpacing.separator(between: settled, and: partial)))
        var tail = AttributedString(partial)
        tail.foregroundColor = DS.Color.liveTail
        text.append(tail)
        return text
    }

    private static func body(_ string: String) -> AttributedString {
        var text = AttributedString(string)
        text.foregroundColor = DS.Color.primaryText
        return text
    }
}

struct LiveQuietLine: View {
    let text: LocalizedStringKey
    var alignment: Alignment = .center

    var body: some View {
        Text(text)
            .font(DS.Font.body)
            .foregroundStyle(DS.Color.secondaryText)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: alignment)
    }
}
