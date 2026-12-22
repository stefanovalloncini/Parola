import SwiftUI
import ParolaCore

struct ConfidenceSection: View {
    let overall: Double?
    let lows: [TranscriptSegment]
    let averages: [TranscriptSegment.ID: Double]

    static let rowLimit = 50

    @Environment(AppModel.self) private var model
    @State private var expanded = false
    @State private var showsAll = false

    var body: some View {
        if let overall {
            InspectorSection(title: "Confidence", level: .nested) {
                summaryRow(overall: overall)
                if !lows.isEmpty {
                    DisclosureGroup(isExpanded: $expanded) {
                        LazyVStack(alignment: .leading, spacing: 4) {
                            ForEach(showsAll ? lows : Array(lows.prefix(Self.rowLimit))) { seg in
                                lowRow(seg)
                            }
                            if lows.count > Self.rowLimit {
                                Button(showsAll ? "Show Less" : "Show All") { showsAll.toggle() }
                                    .buttonStyle(.quiet)
                                    .font(DS.Font.secondary)
                                    .foregroundStyle(DS.Color.accentInk)
                                    .axLeaf("Confidence.Button.ShowAll")
                            }
                        }
                        .padding(.top, DS.Spacing.tight)
                    } label: {
                        Group {
                            if lows.count == 1 {
                                Text("1 low-confidence segment")
                            } else {
                                Text("\(lows.count) low-confidence segments")
                            }
                        }
                        .font(DS.Font.body)
                        .foregroundStyle(DS.Color.secondaryText)
                    }
                }
            }
        }
    }

    private func summaryRow(overall: Double) -> some View {
        HStack(spacing: DS.Spacing.small) {
            Circle()
                .fill(color(for: overall))
                .frame(width: 10, height: 10)
            Text("Overall")
                .font(DS.Font.body)
            Spacer()
            Text(percentLabel(overall))
                .font(DS.Font.body.monospacedDigit())
                .foregroundStyle(DS.Color.secondaryText)
        }
    }

    private func lowRow(_ seg: TranscriptSegment) -> some View {
        Button {
            model.seek(to: seg)
        } label: {
            HStack(spacing: DS.Spacing.tight) {
                Text(Timecode.format(seg.start))
                    .font(model.settings.monospacedTimestamps ? DS.Font.mono : DS.Font.secondaryDigits)
                    .foregroundStyle(DS.Color.accentInk)
                    .frame(width: 50, alignment: .leading)
                Text(seg.text)
                    .font(DS.Font.secondary)
                    .foregroundStyle(DS.Color.primaryText)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 0)
                if let value = averages[seg.id] {
                    Text(percentLabel(value))
                        .font(DS.Font.secondaryDigits)
                        .foregroundStyle(DS.Color.secondaryText)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(QuietButtonStyle(reach: CGSize(width: 5, height: 2)))
        .help("Jump to \(Timecode.format(seg.start))")
    }

    private func color(for value: Double) -> Color {
        DS.confidenceColor(for: SegmentConfidence.bucket(for: value))
    }

    private func percentLabel(_ value: Double) -> String {
        AppFormat.percent(value)
    }
}
