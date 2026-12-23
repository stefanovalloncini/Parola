import SwiftUI

struct AIStatusNote: View {
    enum Kind {
        case unavailable
        case failure

        var symbol: String {
            switch self {
            case .unavailable: "sparkles"
            case .failure: "exclamationmark.triangle.fill"
            }
        }
    }

    let message: String
    var kind: Kind = .unavailable

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.small) {
            Label {
                Text(message)
                    .fixedSize(horizontal: false, vertical: true)
                    .multilineTextAlignment(.leading)
            } icon: {
                Image(systemName: kind.symbol)
            }
            .font(DS.Font.secondary)
            .foregroundStyle(kind == .failure ? DS.Color.dangerText : DS.Color.secondaryText)
            if kind == .unavailable {
                OpenAISettingsButton(leaf: "AIStatusNote.Button.OpenAISettings")
                    .buttonStyle(DSPillButtonStyle(kind: .secondary, size: .compact))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// The way out of an AI-unavailable state: Settings ▸ AI ▸ AI Services, where a cloud provider can take the task.
struct OpenAISettingsButton: View {
    @Environment(AppModel.self) private var model
    let leaf: String
    /// A menu row draws an icon only from a Label.
    var symbol: String?

    var body: some View {
        Button {
            model.openSettings(route: .aiServices)
        } label: {
            if let symbol {
                Label("Open AI Settings…", systemImage: symbol)
            } else {
                Text("Open AI Settings…")
            }
        }
        .axLeaf(leaf)
    }
}
