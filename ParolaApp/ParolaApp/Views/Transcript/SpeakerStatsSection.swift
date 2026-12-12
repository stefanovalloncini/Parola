import SwiftUI
import ParolaCore

struct SpeakerStatsSection: View {
    let stats: [SpeakerStats]

    var body: some View {
        if !stats.isEmpty {
            InspectorSection(title: "Speaking time", level: .nested) {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(stats) { row in
                        StatRow(stats: row)
                    }
                }
            }
        }
    }
}

private struct StatRow: View {
    let stats: SpeakerStats

    @Environment(AppModel.self) private var model

    var body: some View {
        let color = model.peopleController.speakerColor(for: stats.speaker)
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: DS.Spacing.small) {
                Circle()
                    .fill(color)
                    .frame(width: 8, height: 8)
                    .accessibilityHidden(true)
                Text(verbatim: stats.speaker)
                    .font(DS.Font.body)
                    .foregroundStyle(DS.Color.primaryText)
                    .lineLimit(1)
                Spacer(minLength: DS.Spacing.small)
                Text(AppFormat.percent(stats.share))
                    .font(DS.Font.secondaryDigits)
                    .foregroundStyle(DS.Color.secondaryText)
            }
            ShareBar(share: stats.share, color: color)
                .padding(.top, DS.Spacing.tight)
            Text("\(durationLabel) · \(stats.wordCount) words")
                .font(DS.Font.secondaryDigits)
                .foregroundStyle(DS.Color.secondaryText)
                .padding(.top, DS.Spacing.hair)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private var durationLabel: String {
        Timecode.format(stats.durationSeconds.rounded())
    }
}

private struct ShareBar: View {
    let share: Double
    let color: Color

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(DS.Palette.pillFill)
                Capsule()
                    .fill(color)
                    .frame(width: max(4, proxy.size.width * min(max(share, 0), 1)))
            }
        }
        .frame(height: 4)
        .accessibilityHidden(true)
    }
}
