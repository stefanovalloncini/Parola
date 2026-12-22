import SwiftUI
import ParolaCore

struct KindShare: Equatable {
    let category: EntryCategory
    let share: Double

    /// One segment per kind with entries, sized by its share of the total; nothing when there is no total.
    static func shares(counts: [(EntryCategory, Int)]) -> [KindShare] {
        let total = counts.reduce(0) { $0 + max(0, $1.1) }
        guard total > 0 else { return [] }
        return counts.compactMap { category, count in
            count > 0 ? KindShare(category: category, share: Double(count) / Double(total)) : nil
        }
    }
}

struct KindShareBar: View {
    let shares: [KindShare]

    static let height: CGFloat = 8
    static let gap: CGFloat = 2

    var body: some View {
        GeometryReader { proxy in
            let usable = max(0, proxy.size.width - Self.gap * CGFloat(max(0, shares.count - 1)))
            HStack(spacing: Self.gap) {
                ForEach(shares, id: \.category) { share in
                    Rectangle()
                        .fill(DS.categoryTint(for: share.category))
                        .frame(width: usable * share.share)
                }
            }
        }
        .frame(height: Self.height)
        .clipShape(Capsule())
        .accessibilityHidden(true)
        .axLeaf("Bar.Kinds")
    }
}

/// What the library is made of: the share bar, then each kind's count beside its symbol, which is the bar's legend.
struct KindBreakdown: View {
    let counts: [(EntryCategory, Int)]

    var body: some View {
        let shares = KindShare.shares(counts: counts)
        VStack(alignment: .leading, spacing: DS.Spacing.small) {
            if counts.count > 1, !shares.isEmpty {
                KindShareBar(shares: shares)
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: DS.Spacing.large) { legend }
                VStack(alignment: .leading, spacing: DS.Spacing.tight) { legend }
            }
        }
    }

    private var legend: some View {
        ForEach(counts, id: \.0) { category, count in
            KindCount(category: category, count: count)
        }
    }
}

private struct KindCount: View {
    let category: EntryCategory
    let count: Int

    var body: some View {
        HStack(spacing: DS.Spacing.snug) {
            Image(systemName: DS.categorySymbol(for: category))
                .font(DS.Font.secondary)
                .foregroundStyle(DS.categoryTint(for: category))
                .frame(width: 22)
                .accessibilityHidden(true)
            Text(AppFormat.integer(count))
                .font(DS.Font.bodyStrong)
                .monospacedDigit()
                .foregroundStyle(DS.Color.primaryText)
            Text(title)
                .font(DS.Font.body)
                .foregroundStyle(DS.Color.secondaryText)
        }
        .fixedSize()
        .accessibilityElement(children: .combine)
    }

    private var title: LocalizedStringKey {
        switch category {
        case .transcription: return "Transcriptions"
        case .meeting: return "Meetings"
        case .dictation: return "Dictations"
        }
    }
}
