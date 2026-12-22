import AppKit
import SwiftUI
import ParolaCore

/// What Catch Me Up said about the meeting so far, over the live words until it is closed.
struct CatchMeUpCard: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let state = model.catchUp {
            VStack(alignment: .leading, spacing: DS.Spacing.small) {
                HStack(spacing: DS.Spacing.small) {
                    Label("Catch Me Up", systemImage: "sparkles")
                        .font(DS.Font.bodyStrong)
                        .foregroundStyle(DS.Color.primaryText)
                    Spacer(minLength: DS.Spacing.small)
                    if case .ready(let text) = state {
                        Button {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(text, forType: .string)
                        } label: {
                            Image(systemName: "doc.on.doc")
                        }
                        .buttonStyle(.quiet)
                        .help("Copy")
                        .accessibilityLabel("Copy")
                        .axLeaf("Button.CopyCatchUp")
                    }
                    Button { model.dismissCatchUp() } label: {
                        Image(systemName: "xmark")
                    }
                    .buttonStyle(.quiet)
                    .help("Close")
                    .accessibilityLabel("Close")
                    .axLeaf("Button.CloseCatchUp")
                }
                content(state)
            }
            .padding(DS.Spacing.regular)
            .frame(maxWidth: StageLiveText.width, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: DS.Radius.regular, style: .continuous)
                    .fill(DS.Palette.surface)
                    .shadow(color: .black.opacity(0.12), radius: 8, y: 2)
            )
            .overlay(
                RoundedRectangle(cornerRadius: DS.Radius.regular, style: .continuous)
                    .strokeBorder(DS.Color.separator, lineWidth: 1)
            )
            .padding(DS.Spacing.small)
            .axBranch("CatchMeUp")
        }
    }

    @ViewBuilder
    private func content(_ state: CatchUpState) -> some View {
        switch state {
        case .working:
            HStack(spacing: DS.Spacing.small) {
                ProgressView().controlSize(.small)
                Text("Catching up…")
                    .font(DS.Font.secondary)
                    .foregroundStyle(DS.Color.secondaryText)
            }
        case .ready(let text):
            ScrollView {
                MarkdownText(text: text, style: .body)
                    .foregroundStyle(DS.Color.primaryText)
            }
            .frame(maxHeight: 220)
        case .failed(let failure):
            Label { Text(verbatim: failure.message) } icon: { Image(systemName: "exclamationmark.triangle") }
                .font(DS.Font.secondary)
                .foregroundStyle(DS.Color.warningText)
            if failure.opensSettings {
                OpenAISettingsButton(leaf: "Button.OpenAISettings")
                    .buttonStyle(DSPillButtonStyle(kind: .secondary, size: .compact))
            }
        }
    }
}

/// The live panel's and the Stage's way in: a sparkle that summarises the meeting so far.
struct CatchMeUpButton: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Button { model.catchMeUp() } label: {
            Image(systemName: "sparkles")
                .foregroundStyle(DS.Color.secondaryText)
        }
        .buttonStyle(QuietButtonStyle(reach: CGSize(width: 3, height: 3)))
        .disabled(!model.canCatchUp || model.catchUp == .working)
        .help("Catch Me Up: a few points on what has been said so far")
        .accessibilityLabel("Catch Me Up")
        .axLeaf("Button.CatchMeUp")
    }
}
