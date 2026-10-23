import SwiftUI
import ParolaCore

/// The one offer to download yt-dlp and Deno. The link sheet, the search's link page, the failure banner and Settings › Links all show it.
struct LinkToolsSetupCard: View {
    @Environment(AppModel.self) private var model

    /// Both downloads together, rounded up to the next ten megabytes.
    nonisolated static let downloadMegabytes = 80

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.small) {
            HStack(alignment: .top, spacing: DS.Spacing.small) {
                Image(systemName: "info.circle.fill")
                    .foregroundStyle(.tint)
                    .font(DS.Font.heading)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Links need two free tools")
                        .font(DS.Font.heading)
                    Text("Parola downloads yt-dlp and Deno from their GitHub pages, about \(Self.sizeText) in all, and keeps them in its own folder.")
                        .font(DS.Font.secondary)
                        .foregroundStyle(DS.Color.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }

            if let message = model.linkToolsSetupFailureMessage {
                Text(message)
                    .font(DS.Font.secondary)
                    .foregroundStyle(DS.Color.dangerText)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                    .axLeaf("LinkTools.Text.Error")
            }

            actions
        }
        .padding(DS.Spacing.regular)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(DS.Color.surfaceElevated)
        .clipShape(RoundedRectangle(cornerRadius: DS.Radius.regular))
        .environment(\.accessibilityIdentifierPath, [])
    }

    private static var sizeText: String {
        AppFormat.byteSize(Int64(downloadMegabytes) * 1_000_000)
    }

    @ViewBuilder private var actions: some View {
        HStack(spacing: DS.Spacing.small) {
            if model.linkToolsActivity == .settingUp {
                ProgressView().controlSize(.small)
                Text(verbatim: AppModel.linkToolsProgressLine(model.linkToolsProgress))
                    .font(DS.Font.secondary)
                    .foregroundStyle(DS.Color.secondaryText)
                    .lineLimit(1)
                    .axLeaf("LinkTools.Text.Progress")
                Spacer(minLength: 0)
                Button("Cancel") { model.cancelLinkTools() }
                    .buttonStyle(DSPillButtonStyle(kind: .secondary, size: .compact))
                    .axLeaf("LinkTools.Button.Cancel")
            } else if model.linkToolsSetupFailureMessage != nil {
                Button("Try Again") { model.setUpLinkTools() }
                    .buttonStyle(DSPillButtonStyle(kind: .primary, size: .compact))
                    .axLeaf("LinkTools.Button.TryAgain")
            } else {
                Button("Set Up Link Downloads") { model.setUpLinkTools() }
                    .buttonStyle(DSPillButtonStyle(kind: .primary, size: .compact))
                    .disabled(model.linkToolsActivity != .idle)
                    .axLeaf("LinkTools.Button.SetUp")
            }
        }
    }
}
