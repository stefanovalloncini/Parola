import Foundation
import Observation
import ParolaCore
import AppKit
import SwiftUI

/// The sentence being heard, as the segments it touches and the span inside each one's stored text.
struct ReadingHighlight: Equatable, Sendable {
    struct Span: Equatable, Sendable {
        let segmentID: TranscriptSegment.ID
        let range: NSRange
        let inTranslation: Bool
    }

    struct Part: Equatable, Sendable {
        let entryID: String
        let spans: [Span]
        let isPrimary: Bool

        func marks(sideBySide: Bool) -> Marks {
            var marks = Marks()
            for span in spans {
                if !span.inTranslation {
                    marks.original = .range(span.range)
                } else if sideBySide {
                    marks.translation = span.range
                } else if marks.original == nil {
                    marks.original = .whole
                }
            }
            return marks
        }
    }

    enum Extent: Equatable, Sendable {
        case whole
        case range(NSRange)
    }

    struct Marks: Equatable, Sendable {
        var original: Extent?
        var translation: NSRange?
    }

    let entryID: String
    let spans: [Span]

    var primarySegmentID: TranscriptSegment.ID? { spans.first?.segmentID }

    init?(entryID: String, anchors: [ReadingUnit.Anchored]) {
        var spans: [Span] = []
        for anchored in anchors {
            switch anchored.anchor {
            case .segment(let id): spans.append(Span(segmentID: id, range: anchored.range, inTranslation: false))
            case .translation(let id): spans.append(Span(segmentID: id, range: anchored.range, inTranslation: true))
            default: continue
            }
        }
        guard !spans.isEmpty else { return nil }
        self.entryID = entryID
        self.spans = spans
    }

    var parts: [TranscriptSegment.ID: Part] {
        var grouped: [TranscriptSegment.ID: [Span]] = [:]
        for span in spans { grouped[span.segmentID, default: []].append(span) }
        let primary = primarySegmentID
        return grouped.reduce(into: [:]) { result, pair in
            result[pair.key] = Part(entryID: entryID, spans: pair.value, isPrimary: pair.key == primary)
        }
    }

    func spans(for segmentID: TranscriptSegment.ID) -> [Span] {
        spans.filter { $0.segmentID == segmentID }
    }
}

/// One segment's share of the highlight; a card reads only its own, so only the cards that gain or lose it re-run.
@MainActor
@Observable
final class ReadingHighlightSlot {
    var part: ReadingHighlight.Part?

    init(part: ReadingHighlight.Part?) {
        self.part = part
    }
}

@MainActor
enum ReadingHighlightStyle {
    static let washTint = 0.22
    static let washTintIncreased = 0.30
    static let washTintDark = 0.32
    static let washTintDarkIncreased = 0.36

    static func tint(dark: Bool, increasedContrast: Bool) -> Double {
        switch (dark, increasedContrast) {
        case (false, false): washTint
        case (false, true): washTintIncreased
        case (true, false): washTintDark
        case (true, true): washTintDarkIncreased
        }
    }

    /// The highlight colour at a strength that follows the appearance.
    static func wash(increasedContrast: Bool) -> Color {
        guard case .dynamic(let light, let dark) = DS.theme.highlight else {
            return DS.Color.highlight.opacity(tint(dark: false, increasedContrast: increasedContrast))
        }
        return Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            let base = isDark ? dark : light
            return RGBA(base.r, base.g, base.b, tint(dark: isDark, increasedContrast: increasedContrast)).nsColor
        })
    }

    /// A span of the stored text as character offsets into the trimmed body, clamped to it.
    nonisolated static func bodyRange(of range: NSRange, in rawText: String) -> Range<Int>? {
        let body = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        let length = (rawText as NSString).length
        let location = min(max(range.location, 0), length)
        let clamped = NSRange(location: location, length: min(max(range.length, 0), length - location))
        guard let swiftRange = Range(clamped, in: rawText) else { return nil }
        let leading = rawText.prefix(while: { $0.isWhitespace || $0.isNewline }).count
        let start = max(0, rawText.distance(from: rawText.startIndex, to: swiftRange.lowerBound) - leading)
        let end = min(body.count, rawText.distance(from: rawText.startIndex, to: swiftRange.upperBound) - leading)
        guard start < end else { return nil }
        return start..<end
    }

    nonisolated static func bodyRange(of extent: ReadingHighlight.Extent, in rawText: String) -> Range<Int>? {
        switch extent {
        case .whole:
            let count = rawText.trimmingCharacters(in: .whitespacesAndNewlines).count
            return count > 0 ? 0..<count : nil
        case .range(let range):
            return bodyRange(of: range, in: rawText)
        }
    }

    static func attributed(_ rawText: String, extent: ReadingHighlight.Extent?, wash: Color) -> AttributedString {
        var text = AttributedString(rawText.trimmingCharacters(in: .whitespacesAndNewlines))
        if let extent, let range = bodyRange(of: extent, in: rawText) {
            paint(&text, offsets: range, wash: wash)
        }
        return text
    }

    static func paint(_ text: inout AttributedString, offsets: Range<Int>, wash: Color?) {
        let characters = text.characters
        guard
            let low = characters.index(characters.startIndex, offsetBy: offsets.lowerBound, limitedBy: characters.endIndex),
            let high = characters.index(characters.startIndex, offsetBy: offsets.upperBound, limitedBy: characters.endIndex),
            low < high
        else { return }
        text[low..<high].backgroundColor = wash
    }
}
