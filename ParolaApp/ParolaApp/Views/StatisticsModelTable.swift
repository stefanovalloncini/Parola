import SwiftUI
import ParolaCore

/// The timed runs by model, with a total row once there is more than one model to add up.
struct StatisticsModelTable: View {
    let rows: [LibraryStatistics.ModelRow]

    var body: some View {
        Grid(alignment: .leading, horizontalSpacing: DS.Spacing.medium, verticalSpacing: 0) {
            GridRow {
                Text("Model")
                    .frame(maxWidth: .infinity, alignment: .leading)
                columnHeading("Runs")
                columnHeading("Audio")
                columnHeading("Time")
                columnHeading("Speed")
            }
            .font(DS.Font.caption)
            .foregroundStyle(DS.Color.secondaryText)
            .frame(height: DS.Library.modelRowHeight)
            ForEach(rows) { row in
                HairlineRow()
                ModelTableRow(name: AppModel.modelLabel(row.modelName), row: row, emphasis: false)
            }
            if let total = Self.total(of: rows) {
                HairlineRow()
                ModelTableRow(name: String(localized: "Total"), row: total, emphasis: true)
            }
        }
    }

    /// Nil for a single model, whose own row already is the total.
    nonisolated static func total(of rows: [LibraryStatistics.ModelRow]) -> LibraryStatistics.ModelRow? {
        guard rows.count > 1 else { return nil }
        return LibraryStatistics.ModelRow(
            modelName: "",
            runs: rows.reduce(0) { $0 + $1.runs },
            audioSeconds: rows.reduce(0) { $0 + $1.audioSeconds },
            transcriptionSeconds: rows.reduce(0) { $0 + $1.transcriptionSeconds }
        )
    }

    private func columnHeading(_ title: LocalizedStringKey) -> some View {
        Text(title)
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .fixedSize()
            .gridColumnAlignment(.trailing)
    }
}

private struct ModelTableRow: View {
    let name: String
    let row: LibraryStatistics.ModelRow
    let emphasis: Bool

    var body: some View {
        GridRow {
            Text(name)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)
            number(AppFormat.integer(row.runs))
            number(AppFormat.duration(seconds: row.audioSeconds))
            number(AppFormat.duration(seconds: row.transcriptionSeconds))
            number(row.speed.map { TranscriptionSpeed.label($0, locale: AppFormat.locale) } ?? "—")
        }
        .font(emphasis ? DS.Font.bodyStrong.monospacedDigit() : DS.Font.bodyDigits)
        .foregroundStyle(DS.Color.primaryText)
        .frame(height: DS.Library.modelRowHeight)
    }

    private func number(_ text: String) -> some View {
        Text(text)
            .lineLimit(1)
            .fixedSize()
            .gridColumnAlignment(.trailing)
    }
}

private struct HairlineRow: View {
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        DS.Palette.divider.frame(height: 1 / displayScale)
    }
}
