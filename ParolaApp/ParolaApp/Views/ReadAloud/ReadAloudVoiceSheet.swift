import SwiftUI
import ParolaCore

struct ReadAloudVoiceSheet: View {
    let prompt: ReadAloudController.VoicePrompt

    @Environment(AppModel.self) private var model

    private var languageName: String {
        LanguageDisplay.midSentenceName(for: prompt.language) ?? prompt.language
    }

    private var hasBuiltIn: Bool {
        ReadAloudVoices.hasAppleVoice(for: prompt.language, in: model.readAloud.appleInventory)
    }

    private var mode: ReadAloudController.VoicePrompt.Mode {
        model.chooserMode(for: prompt.language)
    }

    private var downloadsHere: Bool {
        model.voiceDownloads.job.map { ReadAloudVoices.key(for: $0.language) == ReadAloudVoices.key(for: prompt.language) } ?? false
    }

    var body: some View {
        SheetFrame(
            titleVerbatim: mode == .noVoice
                ? String(localized: "No voice reads \(languageName)")
                : String(localized: "Choose a voice to read \(languageName)"),
            onClose: { model.dismissVoicePrompt() },
            content: { contentBody },
            footer: { footerBody }
        )
        .sheetSize(width: 560, minHeight: mode == .noVoice ? 120 : 260, maxHeight: 680)
        .footerHasCancel()
        .axBranch("VoiceSheet")
        .voiceAcknowledgementSheet()
        .onDisappear { Task { await model.readAloud.stopPreview() } }
    }

    @ViewBuilder
    private var contentBody: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.regular) {
            switch mode {
            case .choose:
                ScrollView {
                    ReadAloudVoiceCards(language: prompt.language)
                        .padding(.horizontal, 1)
                }
            case .noVoice:
                Text("Download a voice for \(languageName) in System Settings, then come back.")
                    .font(DS.Font.body)
                    .foregroundStyle(DS.Color.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                    .axLeaf("Text.NoVoice")
            }
        }
        .padding(DS.Spacing.regular)
    }

    private var footerBody: some View {
        HStack(spacing: DS.Spacing.small) {
            Button("Get More Voices…") { model.openMoreVoices() }
                .sheetSecondaryAction()
                .axLeaf("Button.MoreVoices")
            Spacer(minLength: 0)
            if mode == .choose, hasBuiltIn {
                Button("Use the built-in voice for now") { Task { await model.readWithBuiltInVoiceForNow() } }
                    .sheetSecondaryAction()
                    .axLeaf("Button.BuiltInForNow")
            }
            Button(LocalizedStringKey(downloadsHere ? "Close" : "Cancel")) { model.dismissVoicePrompt() }
                .sheetSecondaryAction()
                .keyboardShortcut(.cancelAction)
                .axLeaf("Button.Cancel")
        }
    }
}
