import SwiftUI
import ParolaCore

/// The page's headline figures: four in a row where they fit, otherwise two by two, so no tile is ever left alone.
struct StatisticsTiles: View {
    let stats: LibraryStatistics

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: TileGrid.spacing) {
                tiles
            }
            .fixedSize(horizontal: false, vertical: true)
            LazyVGrid(columns: TileGrid.wrappedColumns, spacing: TileGrid.spacing) {
                tiles
            }
        }
    }

    @ViewBuilder
    private var tiles: some View {
        StatTile(
            label: "Transcripts",
            value: AppFormat.integer(stats.totals.entries),
            axID: "Tile.Transcripts"
        )
        StatTile(
            label: "Audio transcribed",
            value: AppFormat.duration(seconds: stats.totals.audioSeconds),
            axID: "Tile.Audio"
        )
        StatTile(
            label: "Words",
            value: stats.totals.wordsCountedFor == 0 ? "—" : AppFormat.integer(stats.totals.words),
            note: StatisticsCopy.words(countedFor: stats.totals.wordsCountedFor, entries: stats.totals.entries),
            axID: "Tile.Words"
        )
        StatTile(
            label: "Average speed",
            value: stats.averageSpeed.map { TranscriptionSpeed.label($0, locale: AppFormat.locale) } ?? "—",
            note: String(localized: "Times real time"),
            axID: "Tile.Speed"
        )
    }
}

enum TileGrid {
    static let count = 4
    static let tileMinimum: CGFloat = DS.Library.statTileMinimum
    static let spacing = DS.Spacing.regular
    static let wrappedColumns = Array(
        repeating: GridItem(.flexible(minimum: tileMinimum), spacing: spacing),
        count: 2
    )

    /// What `ViewThatFits` picks: the single row when its ideal width fits, else the two-column grid.
    static func columns(fitting width: CGFloat) -> Int {
        CGFloat(count) * tileMinimum + CGFloat(count - 1) * spacing <= width ? count : wrappedColumns.count
    }

    static func leavesLoneTile(width: CGFloat) -> Bool {
        let columns = columns(fitting: width)
        return count > columns && count % columns == 1
    }
}

/// A label, its figure, and a line under it that every tile keeps, so tiles with and without a note stay one height.
private struct StatTile: View {
    let label: LocalizedStringKey
    let value: String
    var note: String?
    let axID: String

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.hair) {
            Text(label)
                .font(DS.Font.secondary)
                .foregroundStyle(DS.Color.secondaryText)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
            Text(value)
                .font(DS.Font.title)
                .foregroundStyle(DS.Color.primaryText)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .axLeaf(axID)
            Text(note ?? " ")
                .font(DS.Font.caption)
                .foregroundStyle(DS.Color.secondaryText)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .accessibilityHidden(note == nil)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(DS.Library.statTilePadding)
        .wellBackground()
        // The ideal width is what `ViewThatFits` measures; the text inside scales down rather than widening the tile.
        .frame(minWidth: TileGrid.tileMinimum, idealWidth: TileGrid.tileMinimum, maxWidth: .infinity)
    }
}
