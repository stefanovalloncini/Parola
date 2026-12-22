import SwiftUI

struct UsageRow: View {
    let icon: String
    let label: LocalizedStringKey
    let value: String
    var delete: Delete?

    struct Delete {
        let help: LocalizedStringKey
        let isDeleting: Bool
        let action: () -> Void
    }

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .foregroundStyle(DS.Color.secondaryText)
                .frame(width: 20)
            Text(label)
                .font(DS.Font.bodyStrong)
                .foregroundStyle(DS.Color.secondaryText)
            Spacer()
            if let delete {
                if delete.isDeleting {
                    ProgressView().controlSize(.small)
                } else {
                    Button(action: delete.action) {
                        Image(systemName: "trash")
                    }
                    .buttonStyle(.borderless)
                    .foregroundStyle(DS.Color.secondaryText)
                    .help(delete.help)
                    .accessibilityLabel(Text(delete.help))
                }
            }
            Text(value)
                .font(DS.Font.body.monospacedDigit())
                .foregroundStyle(.primary)
        }
    }
}
