import AppKit
import ParolaCore

extension NSAttributedString.Key {
    static let parolaSegment = NSAttributedString.Key("ParolaSegment")
    static let parolaSpeaker = NSAttributedString.Key("ParolaSpeaker")
    static let parolaTurnStart = NSAttributedString.Key("ParolaTurnStart")
    static let parolaHeading = NSAttributedString.Key("ParolaHeading")
}

struct TranscriptEditorParagraph: Hashable, Sendable {
    struct Piece: Hashable, Sendable {
        let id: TranscriptSegment.ID
        let text: String
    }

    var opening: TranscriptParagraphBuilder.Opening?
    var pieces: [Piece]
    var speaker: String?
    var start: Double
    var heading: Heading?
    var chapterIDs: [Chapter.ID]

    struct Heading: Hashable, Sendable {
        let label: String?
    }

    var length: Int {
        pieces.enumerated().reduce(1) { sum, item in sum + (item.offset > 0 ? 1 : 0) + item.element.text.utf16.count }
    }
}

final class TranscriptEditorHeadingMark: NSObject, Sendable {
    let label: String?
    let showsLine: Bool
    let chapterIDs: [Chapter.ID]

    init(label: String?, showsLine: Bool, chapterIDs: [Chapter.ID]) {
        self.label = label
        self.showsLine = showsLine
        self.chapterIDs = chapterIDs
    }

    override func isEqual(_ object: Any?) -> Bool {
        guard let other = object as? TranscriptEditorHeadingMark else { return false }
        return label == other.label && showsLine == other.showsLine && chapterIDs == other.chapterIDs
    }

    override var hash: Int {
        var hasher = Hasher()
        hasher.combine(label)
        hasher.combine(showsLine)
        hasher.combine(chapterIDs)
        return hasher.finalize()
    }
}

// NSFont is immutable and safe to read from any thread; it only lacks the annotation.
struct TranscriptEditorStyle: Equatable, @unchecked Sendable {
    var font: NSFont
    var leading: CGFloat
    var textColor: NSColor
    var labelFont: NSFont
    var chapterFont: NSFont
    var timeFont: NSFont
    var timestampsShown: Bool

    var turnGap: CGFloat = DS.Layout.turnGap
    var capGap: CGFloat = DS.Spacing.regular
    var tight: CGFloat = DS.Spacing.tight

    var labelLine: CGFloat { Self.lineHeight(labelFont) }
    var chapterLine: CGFloat { Self.lineHeight(chapterFont) }
    var textLine: CGFloat { Self.lineHeight(font) }

    static func lineHeight(_ font: NSFont) -> CGFloat {
        ceil(font.ascender - font.descender + font.leading)
    }

    func showsLine(_ heading: TranscriptEditorParagraph.Heading?) -> Bool {
        guard let heading else { return false }
        return heading.label != nil || timestampsShown
    }

    var chapterBlock: CGFloat { turnGap + chapterLine + 2 * tight }

    func spacingBefore(_ paragraph: TranscriptEditorParagraph) -> CGFloat {
        let line = showsLine(paragraph.heading)
        if line || !paragraph.chapterIDs.isEmpty {
            return turnGap + CGFloat(paragraph.chapterIDs.count) * chapterBlock + (line ? labelLine + tight : 0)
        }
        switch paragraph.opening {
        case .turn, .chapter, .voice: return turnGap
        case .cap: return capGap
        case .pause: return textLine + leading
        case nil: return 0
        }
    }
}

enum TranscriptEditorDocument {
    nonisolated static func paragraphs(
        segments: [TranscriptSegment],
        options: TranscriptParagraphBuilder.Options,
        chapterOpenings: [TranscriptSegment.ID: [Chapter.ID]] = [:]
    ) -> [TranscriptEditorParagraph] {
        var walker = TranscriptParagraphBuilder.Walker(options: options)
        var out: [TranscriptEditorParagraph] = []
        var turnSpeaker: String?
        var shownLabel: String?
        for segment in segments {
            let body = segment.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !body.isEmpty else { continue }
            let opening = walker.next(segment)
            if out.isEmpty || opening != nil {
                var heading: TranscriptEditorParagraph.Heading?
                switch opening {
                case .turn:
                    shownLabel = TranscriptParagraphRule.speakerLabel(for: segment.speaker)
                    turnSpeaker = segment.speaker
                    heading = .init(label: shownLabel)
                case .chapter:
                    heading = .init(label: options.showsSpeakers ? shownLabel : nil)
                case .voice:
                    heading = .init(label: nil)
                case .cap, .pause, nil:
                    heading = nil
                }
                out.append(TranscriptEditorParagraph(
                    opening: opening, pieces: [], speaker: turnSpeaker, start: segment.start,
                    heading: heading, chapterIDs: chapterOpenings[segment.id] ?? []
                ))
            }
            out[out.count - 1].pieces.append(.init(id: segment.id, text: body))
        }
        return out
    }

    nonisolated static func attributed(_ paragraph: TranscriptEditorParagraph, style: TranscriptEditorStyle) -> NSAttributedString {
        let paragraphStyle = NSMutableParagraphStyle()
        paragraphStyle.lineSpacing = style.leading
        paragraphStyle.paragraphSpacingBefore = style.spacingBefore(paragraph)
        var base: [NSAttributedString.Key: Any] = [
            .font: style.font,
            .foregroundColor: style.textColor,
            .paragraphStyle: paragraphStyle,
            .parolaTurnStart: paragraph.start,
        ]
        if let speaker = paragraph.speaker { base[.parolaSpeaker] = speaker }
        if paragraph.heading != nil || !paragraph.chapterIDs.isEmpty {
            base[.parolaHeading] = TranscriptEditorHeadingMark(
                label: paragraph.heading?.label, showsLine: style.showsLine(paragraph.heading), chapterIDs: paragraph.chapterIDs
            )
        }
        let out = NSMutableAttributedString()
        for (index, piece) in paragraph.pieces.enumerated() {
            var attributes = base
            attributes[.parolaSegment] = piece.id
            out.append(NSAttributedString(string: index > 0 ? " " + piece.text : piece.text, attributes: attributes))
        }
        var newline = base
        if let last = paragraph.pieces.last { newline[.parolaSegment] = last.id }
        out.append(NSAttributedString(string: "\n", attributes: newline))
        return out
    }

    nonisolated static func attributed(_ paragraphs: some Collection<TranscriptEditorParagraph>, style: TranscriptEditorStyle) -> NSAttributedString {
        let out = NSMutableAttributedString()
        for paragraph in paragraphs { out.append(attributed(paragraph, style: style)) }
        return out
    }

    nonisolated static func paragraphStarts(_ paragraphs: [TranscriptEditorParagraph]) -> [Int] {
        var starts = [0]
        starts.reserveCapacity(paragraphs.count + 1)
        for paragraph in paragraphs { starts.append(starts[starts.count - 1] + paragraph.length) }
        return starts
    }

    nonisolated static func segmentRanges(_ paragraphs: [TranscriptEditorParagraph]) -> [TranscriptSegment.ID: NSRange] {
        var ranges: [TranscriptSegment.ID: NSRange] = [:]
        var location = 0
        for paragraph in paragraphs {
            for (index, piece) in paragraph.pieces.enumerated() {
                let length = (index > 0 ? 1 : 0) + piece.text.utf16.count
                ranges[piece.id] = NSRange(location: location, length: length)
                location += length
            }
            location += 1
        }
        return ranges
    }

    nonisolated static func runs(of text: NSAttributedString, in range: NSRange? = nil) -> [TranscriptTextRun] {
        let string = text.string as NSString
        let whole = range ?? NSRange(location: 0, length: text.length)
        var runs: [TranscriptTextRun] = []
        var paragraph = 0
        var location = whole.location
        while location < NSMaxRange(whole) {
            let paragraphRange = string.paragraphRange(for: NSRange(location: location, length: 0))
            var contents = paragraphRange
            while contents.length > 0, CharacterSet.newlines.contains(UnicodeScalar(string.character(at: NSMaxRange(contents) - 1)) ?? " ") {
                contents.length -= 1
            }
            let speaker = text.attribute(.parolaSpeaker, at: paragraphRange.location, effectiveRange: nil) as? String
            text.enumerateAttribute(.parolaSegment, in: contents) { value, run, _ in
                let piece = string.substring(with: run)
                if let id = value as? TranscriptSegment.ID {
                    runs.append(TranscriptTextRun(segmentID: id, text: piece, paragraph: paragraph, speaker: speaker))
                } else if let last = runs.last, last.paragraph == paragraph {
                    runs[runs.count - 1].text += piece
                }
            }
            paragraph += 1
            location = NSMaxRange(paragraphRange)
        }
        return runs
    }
}
