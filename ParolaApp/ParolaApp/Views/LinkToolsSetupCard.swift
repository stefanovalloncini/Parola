import SwiftUI
import ParolaCore

/// The one offer to download yt-dlp and Deno. The link sheet, the search's link page, the failure banner and Settings › Links all show it.
struct LinkToolsSetupCard: View {
    @Environment(AppModel.self) private var model

    /// Both downloads together, to the nearest megabyte.
    nonisolated static let downloadMegabytes = 93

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

            if let message = model.linkTools.setupFailureMessage {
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
        .wellBackground()
        .environment(\.accessibilityIdentifierPath, [])
    }

    private static var sizeText: String {
        AppFormat.byteSize(Int64(downloadMegabytes) * 1_000_000)
    }

    @ViewBuilder private var actions: some View {
        HStack(spacing: DS.Spacing.small) {
            if model.linkTools.activity == .settingUp {
                ProgressView().controlSize(.small)
                Text(verbatim: LinkToolsController.progressLine(model.linkTools.progress))
                    .font(DS.Font.secondary)
                    .foregroundStyle(DS.Color.secondaryText)
                    .lineLimit(1)
                    .axLeaf("LinkTools.Text.Progress")
                Spacer(minLength: 0)
                Button("Cancel") { model.linkTools.cancel() }
                    .buttonStyle(DSPillButtonStyle(kind: .secondary, size: .compact))
                    .axLeaf("LinkTools.Button.Cancel")
            } else if model.linkTools.setupFailureMessage != nil {
                Button("Try Again") { Task.immediate { await model.linkTools.setUp() } }
                    .buttonStyle(DSPillButtonStyle(kind: .primary, size: .compact))
                    .axLeaf("LinkTools.Button.TryAgain")
            } else {
                Button("Set Up Link Downloads") { Task.immediate { await model.linkTools.setUp() } }
                    .buttonStyle(DSPillButtonStyle(kind: .primary, size: .compact))
                    .disabled(model.linkTools.activity != .idle)
                    .axLeaf("LinkTools.Button.SetUp")
            }
        }
    }
}
