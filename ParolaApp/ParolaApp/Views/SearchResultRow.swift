import SwiftUI
import ParolaCore

/// A library row whose detail lines are the hits that matched, not the opening of the transcript.
struct SearchResultRow: View {
    /// Hits a row lists once "+N more hits" has opened it; a transcript with hundreds keeps the rest for Find.
    static let expandedLimit = 100

    let display: LibraryRowDisplay
    let match: LibrarySearchIndex.Match?
    var hits: LibrarySearchEntryHits?
    var isSelected: Bool = false
    /// Set for the whole list, so a row without a time still lines its snippet up with the rows that have one.
    var showsTimestamp: Bool = true
    /// The list's own hover and "…" slot, as a browse row has, so date and duration sit on the same columns on both pages.
    var hovered: Bool?
    var hidesDivider = false
    var titleAccessory: AnyView?
    var titleQuery: String?
    var openHit: (LibrarySearchHit) -> Void = { _ in }
    var loadAllHits: () -> Void = {}

    @State private var expanded = false

    var body: some View {
        EntryRow(
            display: display,
            detail: detail,
            isSelected: isSelected,
            hovered: hovered,
            titleAccessory: titleAccessory,
            titleQuery: titleQuery,
            hidesDivider: hidesDivider,
            accessory: { accessory },
            trailingActions: { EmptyView() }
        )
    }

    private var listedHits: [LibrarySearchHit] {
        guard let hits else { return [] }
        return expanded ? Array(hits.hits.prefix(Self.expandedLimit)) : Array(hits.hits.prefix(AppModel.searchHitsShown))
    }

    private var detail: EntryRowDetail {
        let listed = listedHits
        guard let hits, !listed.isEmpty else { return legacyDetail }
        return .hits(EntryHitLines(
            lines: listed.map(line(for:)),
            tags: Self.tags(titleMatch: match?.titleMatch == true, hitCount: hits.total, onFileName: matchedFileName != nil),
            moreHits: expanded ? 0 : max(0, hits.total - listed.count),
            showMore: {
                expanded = true
                if hits.hits.count < hits.total { loadAllHits() }
            }
        ))
    }

    /// An entry with no transcript hit: its title matched, or its summary, notes or speakers did.
    private var legacyDetail: EntryRowDetail {
        if let matchedFileName {
            let name = SearchSnippetText.attributedTitle(matchedFileName, query: titleQuery ?? "", font: DS.Font.secondary)
            return .snippet(name, timecode: nil, reservesTimecode: showsTimestamp)
        }
        if match?.titleMatch == true {
            return .hits(EntryHitLines(lines: [], tags: Self.tags(titleMatch: true, hitCount: 0)))
        }
        return .snippet(snippetText, timecode: Self.timestamp(for: match), reservesTimecode: showsTimestamp)
    }

    /// The file's name, when that is what matched and the row shows the AI title over it.
    private var matchedFileName: String? {
        guard match?.titleMatch == true, let titleQuery, !display.displayTitle.localizedStandardContains(titleQuery) else { return nil }
        return LibraryEntryDisplay.fileNameBehindAITitle(of: display.entry, showsAITitle: display.title == display.entry.aiTitle ? .always : .never)
    }

    private func line(for hit: LibrarySearchHit) -> EntryHitLine {
        EntryHitLine(
            id: hit.segmentIndex,
            timecode: Timecode.format(hit.seconds),
            text: SearchSnippetText.attributed(hit.snippet, highlights: hit.highlights, tinted: !isSelected),
            open: { openHit(hit) }
        )
    }

    static func tags(titleMatch: Bool, hitCount: Int, onFileName: Bool = false) -> [String] {
        var tags: [String] = []
        if titleMatch { tags.append(onFileName ? String(localized: "File name match") : String(localized: "Title match")) }
        if hitCount > 1 { tags.append(String(localized: "\(hitCount) hits")) }
        return tags
    }

    /// nil for an entry matched on its title, summary or speakers, none of which are spoken at a time.
    nonisolated static func timestamp(for match: LibrarySearchIndex.Match?) -> String? {
        match?.firstHit.map { Timecode.format($0.seconds) }
    }

    /// A space, not nothing: an entry matched on its title alone still has to be as tall as its neighbours.
    private var snippetText: AttributedString {
        guard let match, !match.snippet.isEmpty else { return AttributedString(" ") }
        return SearchSnippetText.attributed(match, tinted: !isSelected)
    }

    @ViewBuilder
    private var accessory: some View {
        if hits?.hits.isEmpty != false, match?.titleMatch != true, let count = match?.matchCount, count > 0 {
            LabelChip(title: LibraryListContent.matchesLabel(count), onAccent: isSelected)
        }
    }
}
