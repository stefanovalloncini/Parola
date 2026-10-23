import SwiftUI
import ParolaCore

/// A library row whose detail line is the hit that matched, not the opening of the transcript.
struct SearchResultRow: View {
    let display: LibraryRowDisplay
    let match: LibrarySearchIndex.Match?
    var isSelected: Bool = false
    /// Set for the whole list, so a row without a time still lines its snippet up with the rows that have one.
    var showsTimestamp: Bool = true
    /// The list's own hover and "…" slot, as a browse row has, so date and duration sit on the same columns on both pages.
    var hovered: Bool?
    var titleAccessory: AnyView?
    var titleQuery: String?

    var body: some View {
        EntryRow(
            display: display,
            detail: .snippet(
                snippetText,
                timecode: Self.timestamp(for: match),
                reservesTimecode: showsTimestamp
            ),
            isSelected: isSelected,
            hovered: hovered,
            titleAccessory: titleAccessory,
            titleQuery: titleQuery,
            accessory: { matchCount },
            trailingActions: { EmptyView() }
        )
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
    private var matchCount: some View {
        if let count = match?.matchCount, count > 0 {
            LabelChip(title: LibraryListContent.matchesLabel(count), onAccent: isSelected)
        }
    }
}
