import SwiftUI
import ParolaCore

struct WordFrequencySection: View {
    nonisolated static let limit = 12

    @Environment(AppModel.self) private var model
    let entries: [WordFrequency.Entry]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !entries.isEmpty {
                InspectorSection(title: "Top words", level: .nested) {
                    let maxCount = entries.first?.count ?? 1
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(entries) { entry in
                            WordFrequencyBar(
                                word: entry.word,
                                count: entry.count,
                                fraction: Double(entry.count) / Double(max(1, maxCount))
                            ) {
                                model.findWord(entry.word)
                            }
                        }
                    }
                }
            }
        }
    }
}

private struct WordFrequencyBar: View {
    let word: String
    let count: Int
    let fraction: Double
    let action: () -> Void

    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Text(word)
                    .font(DS.Font.secondary)
                    .foregroundStyle(DS.Color.primaryText)
                    .frame(width: 80, alignment: .leading)
                    .lineLimit(1)
                GeometryReader { proxy in
                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(DS.Palette.pillFill)
                        Capsule()
                            .fill(DS.Color.accent.opacity(hovering ? 0.65 : 0.45))
                            .frame(width: max(2, proxy.size.width * fraction))
                    }
                }
                .frame(height: 6)
                Text("\(count)")
                    .font(DS.Font.secondaryDigits)
                    .foregroundStyle(DS.Color.secondaryText)
                    .frame(width: 24, alignment: .trailing)
            }
            .padding(.vertical, 1)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .rowStateAnimation(hovering)
        .help("Find “\(word)” in transcript")
        .axLeaf("WordFrequency.Button.FindWord")
    }
}
