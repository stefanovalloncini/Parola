import SwiftUI

struct PermissionRow: View {
    let title: String
    let detail: String
    let granted: Bool
    let axID: String
    let action: () -> Void
    let actionLabel: String
    /// Off when the current settings don't use this permission: no dot, no warning, nothing to allow.
    var needed: Bool = true
    /// Reset and ask again, for a switch that is on in System Settings but belongs to another build of Parola.
    var reset: (() -> Void)?

    private var offersReset: Bool { needed && reset != nil }

    private var description: String {
        guard offersReset else { return detail }
        let stale = granted
            ? String(localized: "Granted, but recordings stay silent? Parola's permission may be out of date.")
            : FailureText.staleGrant()
        return detail + " " + stale
    }

    var body: some View {
        SettingRow(titleVerbatim: title, descriptionVerbatim: description) {
            HStack(spacing: 8) {
                if needed {
                    status
                } else {
                    Text("Not needed")
                        .font(DS.Font.caption)
                        .foregroundStyle(DS.Color.secondaryText)
                }
            }
        }
    }

    @ViewBuilder
    private var status: some View {
        Circle()
            .fill(granted ? DS.Palette.success : DS.Palette.warning)
            .frame(width: 8, height: 8)
        Text(granted ? String(localized: "Granted") : String(localized: "Not granted"))
            .font(DS.Font.caption)
            .foregroundStyle(DS.Color.secondaryText)
        if !granted {
            Button(actionLabel, action: action)
                .axLeaf(axID)
        }
        if offersReset, let reset {
            Button("Reset and ask again", action: reset)
                .axLeaf(axID + ".Reset")
        }
    }
}
