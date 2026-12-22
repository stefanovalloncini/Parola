import SwiftUI
import ParolaCore

/// Confirm and Not Them for a speaker whose name came from their voice: the same two items in every menu that offers them.
enum VoiceNameAnswers {
    static let symbol = "waveform"

    @MainActor
    static func items(
        person: UUID, model: AppModel, leafPrefix: String, answered: @escaping () -> Void = {}
    ) -> [MenuActionItem] {
        [
            MenuActionItem(id: "confirmVoiceName", title: Text("Confirm"), symbol: "checkmark", leaf: "\(leafPrefix).ConfirmVoiceName") {
                answered()
                Task { await model.confirmVoiceName(person: person) }
            },
            MenuActionItem(id: "notThem", title: Text("Not Them"), symbol: "xmark", leaf: "\(leafPrefix).NotThem") {
                answered()
                Task { await model.rejectVoiceName(person: person) }
            },
        ]
    }

    static var spokenMark: String { String(localized: "Named by voice") }
}

/// The quiet line under a speaker named by voice; Confirm and Not Them drop under the mark when the line is too narrow.
struct VoiceNameMark: View {
    let person: UUID
    let leafPrefix: String
    var answered: () -> Void = {}

    @Environment(AppModel.self) private var model

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: DS.Spacing.regular) {
                mark
                answers
            }
            VStack(alignment: .leading, spacing: DS.Spacing.tight) {
                mark
                answers
            }
        }
    }

    private var mark: some View {
        Label("Named by voice", systemImage: VoiceNameAnswers.symbol)
            .font(DS.Font.secondary)
            .foregroundStyle(DS.Color.secondaryText)
            .lineLimit(1)
            .fixedSize()
            // VoiceOver reads the mark with the speaker's name.
            .accessibilityHidden(true)
    }

    private var answers: some View {
        HStack(spacing: DS.Spacing.regular) {
            ForEach(VoiceNameAnswers.items(person: person, model: model, leafPrefix: leafPrefix, answered: answered)) { item in
                Button(action: item.perform) {
                    item.title
                        .font(DS.Font.secondary)
                        .foregroundStyle(DS.Color.accentInk)
                }
                .buttonStyle(.quiet)
                .fixedSize()
                .axLeaf(item.leaf)
            }
        }
    }
}
