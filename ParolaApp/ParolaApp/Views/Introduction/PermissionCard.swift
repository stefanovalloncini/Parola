import SwiftUI

/// One of the permissions the introduction asks for.
struct PermissionCard: View {
    struct Status: Equatable {
        let label: LocalizedStringKey?
        let showsAction: Bool

        init(granted: Bool) {
            label = granted ? "Granted" : nil
            showsAction = !granted
        }
    }

    let symbol: String
    let title: String
    let detail: String
    let granted: Bool
    let axID: String
    let action: () -> Void
    let actionLabel: String

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            TintedIconChip(symbol: symbol, tint: DS.Color.accent, side: DS.Intro.chipSide)
            Text(verbatim: title)
                .font(DS.Font.heading)
                .foregroundStyle(DS.Color.primaryText)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, DS.Spacing.small)
            Text(verbatim: detail)
                .font(DS.Font.body)
                .foregroundStyle(DS.Color.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, DS.Spacing.tight)
            Spacer(minLength: DS.Spacing.regular)
            slot(Status(granted: granted))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(DS.Spacing.medium)
        .introCard()
    }

    /// Both halves stay in the tree so the check can bounce when a grant lands.
    private func slot(_ status: Status) -> some View {
        ZStack(alignment: .leading) {
            Button(actionLabel, action: action)
                .buttonStyle(DSPillButtonStyle(kind: .secondary, size: .compact))
                .lineLimit(1)
                // "Apri Impostazioni di Sistema…" is 15 pt wider than a third of the column.
                .minimumScaleFactor(0.85)
                .axLeaf(axID)
                .opacity(status.showsAction ? 1 : 0)
                .disabled(!status.showsAction)
                .accessibilityHidden(!status.showsAction)
            HStack(spacing: DS.Spacing.snug) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 13))
                    .foregroundStyle(DS.Color.successText)
                    .symbolEffect(.bounce, options: .nonRepeating, value: granted && !reduceMotion)
                if let label = status.label {
                    Text(label)
                        .font(DS.Font.secondary)
                        .foregroundStyle(DS.Color.secondaryText)
                }
            }
            .opacity(status.showsAction ? 0 : 1)
            .accessibilityElement(children: .combine)
            .accessibilityHidden(status.showsAction)
        }
        .frame(height: DS.Intro.permissionSlotHeight, alignment: .leading)
        .animation(DS.Motion.crossfade, value: granted)
    }
}
