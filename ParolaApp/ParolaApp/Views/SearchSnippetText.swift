import SwiftUI
import ParolaCore

/// The matching line under a search result, with the terms the index found picked out.
enum SearchSnippetText {
    /// The Mono preset's accent is a grey: tinting with it would read as lighter body text, not as a hit.
    @MainActor static var accentReadsAsTint: Bool { DS.theme.accentInk.readsAsTint }

    /// `tinted` is off on a selected row, where the accent is already the background: the weight carries the hit instead.
    @MainActor static func attributed(_ match: LibrarySearchIndex.Match, tinted: Bool = true) -> AttributedString {
        attributed(match.snippet, highlights: match.highlights, tinted: tinted)
    }

    @MainActor static func attributed(_ snippet: String, highlights: [LibrarySearchIndex.Highlight], tinted: Bool = true) -> AttributedString {
        let tints = tinted && accentReadsAsTint
        let characters = Array(snippet)
        var text = AttributedString()
        var cursor = 0
        for range in markedRanges(snippet: snippet, highlights: highlights) where range.lowerBound >= cursor {
            if range.lowerBound > cursor {
                text.append(AttributedString(String(characters[cursor..<range.lowerBound])))
            }
            var hit = AttributedString(String(characters[range]))
            if tints { hit.foregroundColor = DS.Color.accentInk }
            hit.font = DS.Font.bodyStrong
            text.append(hit)
            cursor = range.upperBound
        }
        if cursor < characters.count {
            text.append(AttributedString(String(characters[cursor...])))
        }
        return text
    }

    /// A result's title with the query's terms and quoted phrases in bold, as the snippet picks out its own hits; the index keeps no title ranges, so they are found here.
    static func attributedTitle(_ title: String, query: String, font: Font = DS.Font.heading) -> AttributedString {
        var text = AttributedString(title)
        let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
        let parsed = LibrarySearchQuery(query)
        let terms = parsed.plain.split(whereSeparator: \.isWhitespace).map(String.init) + parsed.phrases
        for term in terms {
            var cursor = title.startIndex
            while cursor < title.endIndex, let range = title.range(of: term, options: options, range: cursor..<title.endIndex) {
                if let hit = Range(range, in: text) { text[hit].font = font.weight(.bold) }
                cursor = range.upperBound
            }
        }
        return text
    }

    /// The index counts in characters, so the ranges do too — clamped to what the snippet holds.
    static func markedRanges(_ match: LibrarySearchIndex.Match) -> [Range<Int>] {
        markedRanges(snippet: match.snippet, highlights: match.highlights)
    }

    static func markedRanges(snippet: String, highlights: [LibrarySearchIndex.Highlight]) -> [Range<Int>] {
        let count = snippet.count
        return highlights.compactMap { highlight in
            guard highlight.length > 0, highlight.start >= 0, highlight.start < count else { return nil }
            return highlight.start..<min(highlight.start + highlight.length, count)
        }.sorted { $0.lowerBound < $1.lowerBound }
    }
}
