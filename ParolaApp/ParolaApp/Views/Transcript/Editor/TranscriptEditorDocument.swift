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

struct TranscriptEditorCursor: Sendable, Equatable {
    var walker: TranscriptParagraphBuilder.Walker
    var turnSpeaker: String?
    var shownLabel: String?
    var segment: Int

    func walksOn(like other: TranscriptEditorCursor) -> Bool {
        walker == other.walker && turnSpeaker == other.turnSpeaker && shownLabel == other.shownLabel
    }
}

struct TranscriptEditorLayout: Sendable {
    var paragraphs: [TranscriptEditorParagraph] = []
    var cursors: [TranscriptEditorCursor] = []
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
        layout(segments: segments, options: options, chapterOpenings: chapterOpenings).paragraphs
    }

    nonisolated static func layout(
        segments: [TranscriptSegment],
        options: TranscriptParagraphBuilder.Options,
        chapterOpenings: [TranscriptSegment.ID: [Chapter.ID]] = [:]
    ) -> TranscriptEditorLayout {
        let start = TranscriptEditorCursor(walker: .init(options: options), segment: 0)
        let walked = walk(segments, from: start, options: options, chapterOpenings: chapterOpenings).layout
        return placeholding(walked, segments: segments, options: options)
    }

    nonisolated static func placeholding(
        _ layout: TranscriptEditorLayout, segments: [TranscriptSegment], options: TranscriptParagraphBuilder.Options
    ) -> TranscriptEditorLayout {
        guard layout.paragraphs.isEmpty, let first = segments.first else { return layout }
        return TranscriptEditorLayout(
            paragraphs: [TranscriptEditorParagraph(
                opening: nil, pieces: [.init(id: first.id, text: "")], speaker: nil, start: first.start, heading: nil, chapterIDs: []
            )],
            cursors: [TranscriptEditorCursor(walker: .init(options: options), segment: 0)]
        )
    }

    struct Relaid {
        let layout: TranscriptEditorLayout
        let old: Range<Int>
        let new: Range<Int>
    }

    // Walks from the first paragraph of `span` until the walk is back in step with the old layout past the edit.
    nonisolated static func relaid(
        _ old: TranscriptEditorLayout, from oldSegments: [TranscriptSegment], to segments: [TranscriptSegment],
        span: ClosedRange<Int>, options: TranscriptParagraphBuilder.Options, chapterOpenings: [TranscriptSegment.ID: [Chapter.ID]]
    ) -> Relaid? {
        let low = span.lowerBound
        guard old.cursors.count == old.paragraphs.count, span.upperBound < old.paragraphs.count else { return nil }
        let start = old.cursors[low]
        let windowEnd = span.upperBound + 1 < old.cursors.count ? old.cursors[span.upperBound + 1].segment : oldSegments.count
        let shift = segments.count - oldSegments.count
        let suffix = min(windowEnd + 1, oldSegments.count)
        guard start.segment <= segments.count, suffix + shift >= start.segment, suffix + shift <= segments.count,
              segments[..<start.segment].elementsEqual(oldSegments[..<start.segment]),
              segments[(suffix + shift)...].elementsEqual(oldSegments[suffix...]) else { return nil }
        let walked = walk(segments, from: start, options: options, chapterOpenings: chapterOpenings) { index, cursor in
            let oldIndex = index - shift
            guard oldIndex > windowEnd, let paragraph = paragraph(startingAt: oldIndex, in: old.cursors) else { return nil }
            return cursor.walksOn(like: old.cursors[paragraph]) ? paragraph : nil
        }
        guard low == 0 || walked.layout.paragraphs.first?.opening != nil else { return nil }
        let resumed = walked.stoppedAt ?? old.paragraphs.count
        if low == 0, resumed == old.paragraphs.count, walked.layout.paragraphs.isEmpty {
            let placeholder = placeholding(walked.layout, segments: segments, options: options)
            return Relaid(layout: placeholder, old: 0..<resumed, new: 0..<placeholder.paragraphs.count)
        }
        var layout = TranscriptEditorLayout()
        layout.paragraphs = Array(old.paragraphs[..<low]) + walked.layout.paragraphs + old.paragraphs[resumed...]
        layout.cursors = Array(old.cursors[..<low]) + walked.layout.cursors + old.cursors[resumed...].map {
            var cursor = $0
            cursor.segment += shift
            return cursor
        }
        return Relaid(layout: layout, old: low..<resumed, new: low..<(low + walked.layout.paragraphs.count))
    }

    private nonisolated static func paragraph(startingAt segment: Int, in cursors: [TranscriptEditorCursor]) -> Int? {
        var low = 0
        var high = cursors.count - 1
        while low <= high {
            let mid = (low + high) / 2
            if cursors[mid].segment == segment { return mid }
            if cursors[mid].segment < segment { low = mid + 1 } else { high = mid - 1 }
        }
        return nil
    }

    private nonisolated static func walk(
        _ segments: [TranscriptSegment], from start: TranscriptEditorCursor, options: TranscriptParagraphBuilder.Options,
        chapterOpenings: [TranscriptSegment.ID: [Chapter.ID]], stop: (Int, TranscriptEditorCursor) -> Int? = { _, _ in nil }
    ) -> (layout: TranscriptEditorLayout, stoppedAt: Int?) {
        var cursor = start
        var out = TranscriptEditorLayout()
        for index in segments.indices[min(start.segment, segments.count)...] {
            let segment = segments[index]
            let body = segment.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !body.isEmpty else { continue }
            cursor.segment = index
            if !out.paragraphs.isEmpty, let paragraph = stop(index, cursor) { return (out, paragraph) }
            let before = cursor
            let opening = cursor.walker.next(segment)
            if out.paragraphs.isEmpty || opening != nil {
                var heading: TranscriptEditorParagraph.Heading?
                switch opening {
                case .turn:
                    cursor.shownLabel = TranscriptParagraphRule.speakerLabel(for: segment.speaker)
                    cursor.turnSpeaker = segment.speaker
                    heading = .init(label: cursor.shownLabel)
                case .chapter:
                    heading = .init(label: options.showsSpeakers ? cursor.shownLabel : nil)
                case .voice:
                    heading = .init(label: nil)
                case .cap, .pause, nil:
                    heading = nil
                }
                out.cursors.append(before)
                out.paragraphs.append(TranscriptEditorParagraph(
                    opening: opening, pieces: [], speaker: cursor.turnSpeaker, start: segment.start,
                    heading: heading, chapterIDs: chapterOpenings[segment.id] ?? []
                ))
            }
            out.paragraphs[out.paragraphs.count - 1].pieces.append(.init(id: segment.id, text: body))
        }
        return (out, nil)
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

    nonisolated static func estimatedRuns(in text: String, words: [WordTiming]) -> [NSRange] {
        let tokens = tokenRanges(text as NSString)
        guard tokens.count == words.count else {
            let whole = NSRange(location: 0, length: text.utf16.count)
            return words.allSatisfy { $0.estimated == true } && whole.length > 0 ? [whole] : []
        }
        var runs: [NSRange] = []
        var open: NSRange?
        for (token, word) in zip(tokens, words) {
            if word.estimated == true {
                open = open.map { NSUnionRange($0, token) } ?? token
            } else if let run = open {
                runs.append(run)
                open = nil
            }
        }
        if let open { runs.append(open) }
        return runs
    }

    nonisolated static func tokenRanges(_ string: NSString) -> [NSRange] {
        var ranges: [NSRange] = []
        var start: Int?
        for index in 0..<string.length {
            let space = TranscriptEditorBurst.isSpace(string.character(at: index))
            if !space, start == nil { start = index }
            if space, let open = start {
                ranges.append(NSRange(location: open, length: index - open))
                start = nil
            }
        }
        if let open = start { ranges.append(NSRange(location: open, length: string.length - open)) }
        return ranges
    }

    nonisolated static func matchRanges(
        _ matches: [TranscriptMatch], segments: [TranscriptSegment.ID: TranscriptSegment], ranges: (TranscriptSegment.ID) -> NSRange?
    ) -> [(id: TranscriptMatch.ID, range: NSRange)] {
        matches.compactMap { match in
            guard let text = segments[match.segmentID]?.text, let run = ranges(match.segmentID) else { return nil }
            let raw = text as NSString
            let body = text.trimmingCharacters(in: .whitespacesAndNewlines).utf16.count
            var leading = 0
            while leading < raw.length, TranscriptEditorBurst.isSpace(raw.character(at: leading)) { leading += 1 }
            let lower = match.range.lowerBound - leading
            let upper = match.range.upperBound - leading
            guard lower >= 0, upper <= body, lower < upper, run.length >= body else { return nil }
            return (match.id, NSRange(location: run.location + run.length - body + lower, length: upper - lower))
        }
    }
}
