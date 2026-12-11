import SwiftUI
import ParolaCore

struct FeaturesScene: View {
    @Environment(AppModel.self) private var model

    static func rows(features: FeatureSet) -> [FeatureRow.Item] {
        var items = [
            FeatureRow.Item(
                kind: .transcribe,
                symbol: DS.categorySymbol(for: .transcription),
                title: features.isEnabled(.youtube) ? "Transcribe files and links" : "Transcribe files",
                line: features.isEnabled(.youtube)
                    ? "Drop audio or video, or paste a YouTube link."
                    : "Drop audio or video files."
            )
        ]
        if features.isEnabled(.meetings) {
            items.append(FeatureRow.Item(
                kind: .meetings,
                symbol: DS.categorySymbol(for: .meeting),
                title: "Record meetings",
                line: "Offers to record when a call starts."
            ))
        }
        if features.isEnabled(.dictation) {
            items.append(FeatureRow.Item(
                kind: .dictation,
                symbol: DS.categorySymbol(for: .dictation),
                title: "Dictate in any app",
                line: "Hold a key and speak. The words land where you type."
            ))
        }
        if features.isEnabled(.liveCaptions) {
            items.append(FeatureRow.Item(
                kind: .captions,
                symbol: "captions.bubble",
                title: "Live captions",
                line: "Your words as subtitles, in a panel that stays on top."
            ))
        }
        return items
    }

    /// Two cards to a row, in order; an odd last card sits alone in the last row.
    static func arrangement(count: Int) -> [[Int]] {
        stride(from: 0, to: max(0, count), by: 2).map { start in
            Array(start..<min(start + 2, count))
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.large) {
            Text("What it does.")
                .font(DS.Font.hero)
                .tracking(DS.Tracking.hero)
                .foregroundStyle(DS.Color.primaryText)
                .sceneEntrance(order: 0)
            grid
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var grid: some View {
        let items = Self.rows(features: model.features)
        let hotkeyName = HotkeyDisplay.description(
            keyCode: model.settings.dictationKeyCode,
            modifiers: model.settings.dictationModifierFlags
        )
        return VStack(alignment: .leading, spacing: DS.Spacing.medium) {
            ForEach(Self.arrangement(count: items.count), id: \.self) { indices in
                HStack(alignment: .top, spacing: DS.Spacing.medium) {
                    ForEach(indices, id: \.self) { index in
                        FeatureCard(item: items[index], hotkeyName: hotkeyName)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .sceneEntrance(order: 1 + index)
                    }
                    if indices.count == 1 {
                        Color.clear
                            .frame(maxWidth: .infinity, maxHeight: 0)
                            .allowsHitTesting(false)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

struct FeatureRow: View {
    struct Item: Identifiable, Equatable {
        let kind: FeatureVignetteKind
        let symbol: String
        let title: LocalizedStringKey
        let line: LocalizedStringKey
        var id: String { symbol }
    }

    let item: Item

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            TintedIconChip(symbol: item.symbol, tint: DS.Color.accent, side: DS.Intro.chipSide)
            Text(item.title)
                .font(DS.Font.heading)
                .foregroundStyle(DS.Color.primaryText)
                .lineLimit(2)
                .padding(.top, DS.Spacing.small)
            Text(item.line)
                .font(DS.Font.body)
                .foregroundStyle(DS.Color.secondaryText)
                .lineLimit(3)
                .padding(.top, DS.Spacing.tight)
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}
