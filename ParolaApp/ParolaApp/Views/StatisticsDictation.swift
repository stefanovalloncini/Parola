import SwiftUI
import ParolaCore

/// What the dictations in the shown span add up to: two tiles, then the apps they went to.
struct StatisticsDictationBand: View {
    let summary: LibraryStatistics.Dictation
    let range: ActivityRange

    /// The band belongs to people who dictate: a library without a single dictation never shows it.
    static func shows(_ stats: LibraryStatistics) -> Bool {
        stats.totals.count(.dictation) > 0
    }

    var body: some View {
        if summary.dictations == 0 {
            Text(StatisticsCopy.noDictation(range: range))
                .font(DS.Font.secondaryDigits)
                .foregroundStyle(DS.Color.secondaryText)
                .axLeaf("Text.NoDictation")
        } else {
            VStack(alignment: .leading, spacing: DS.Spacing.large) {
                HStack(spacing: TileGrid.spacing) {
                    StatTile(label: "Words dictated", value: AppFormat.integer(summary.words), axID: "Tile.WordsDictated")
                        .accessibilityElement(children: .combine)
                    StatTile(
                        label: "Speaking pace",
                        value: summary.wordsPerMinute.map { AppFormat.integer($0) } ?? "—",
                        note: String(localized: "words per minute"),
                        axID: "Tile.SpeakingPace"
                    )
                    .accessibilityElement(children: .combine)
                }
                .fixedSize(horizontal: false, vertical: true)
                if let top = summary.apps.first?.words {
                    VStack(alignment: .leading, spacing: DS.Spacing.small) {
                        SectionCaption("Where you dictate", level: .nested)
                        ForEach(summary.apps) { app in
                            DictationAppRow(app: app, share: top > 0 ? Double(app.words) / Double(top) : 0)
                        }
                    }
                }
            }
        }
    }
}

private struct DictationAppRow: View {
    let app: LibraryStatistics.Dictation.AppRow
    let share: Double

    @Environment(\.sourceAppIcons) private var injectedIcons

    private static let iconSide: CGFloat = 18
    private static let barHeight: CGFloat = 4

    var body: some View {
        HStack(alignment: .top, spacing: DS.Spacing.small) {
            Image(nsImage: (injectedIcons ?? .shared).icon(for: app.bundleID) ?? SourceAppIcon.genericAppIcon)
                .resizable()
                .interpolation(.high)
                .scaledToFit()
                .frame(width: Self.iconSide, height: Self.iconSide)
            VStack(alignment: .leading, spacing: DS.Spacing.tight) {
                HStack(alignment: .firstTextBaseline, spacing: DS.Spacing.small) {
                    Text(app.name)
                        .font(DS.Font.body)
                        .foregroundStyle(DS.Color.primaryText)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: DS.Spacing.small)
                    Text(AppFormat.integer(app.words))
                        .font(DS.Font.bodyDigits)
                        .foregroundStyle(DS.Color.secondaryText)
                        .multilineTextAlignment(.trailing)
                        .fixedSize()
                }
                Color.clear
                    .frame(height: Self.barHeight)
                    .overlay(alignment: .leading) {
                        GeometryReader { proxy in
                            Capsule()
                                .fill(DS.Color.accent)
                                .frame(width: max(Self.barHeight, proxy.size.width * share))
                        }
                    }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(StatisticsCopy.appRow(name: app.name, words: app.words))
        .axLeaf("Row.DictationApp.\(app.bundleID)")
    }
}
