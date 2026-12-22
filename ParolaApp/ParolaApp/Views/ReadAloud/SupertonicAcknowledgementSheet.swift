import SwiftUI

/// Shown once, before the first Supertonic download.
struct SupertonicAcknowledgementSheet: View {
    let onAgree: () -> Void
    let onCancel: () -> Void

    var body: some View {
        SheetFrame(title: "Before you download this voice", onClose: onCancel) {
            VStack(alignment: .leading, spacing: DS.Spacing.regular) {
                Text("Supertonic is released under the BigScience OpenRAIL-M license. You can use the voice for free, within these limits:")
                    .font(DS.Font.body)
                    .foregroundStyle(DS.Color.primaryText)
                    .fixedSize(horizontal: false, vertical: true)
                VStack(alignment: .leading, spacing: DS.Spacing.small) {
                    restriction("Don't use it in any way that breaks the law.")
                    restriction("Don't harm or exploit children.")
                    restriction("Don't harass or defame anyone, or pass yourself off as someone else without their consent.")
                    restriction("Don't use it to spread false information meant to hurt someone, or personal data that could be used against them.")
                    restriction("If you publish the speech, say that a computer generated it.")
                    restriction("Don't exploit people's vulnerabilities because of their age, disability or social situation.")
                    restriction("Don't use it for automated decisions about someone's legal rights, for discrimination, for medical advice, or in courts, policing, immigration or asylum cases.")
                }
                Text("The full text is in Acknowledgements, in the About window.")
                    .font(DS.Font.secondary)
                    .foregroundStyle(DS.Color.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(DS.Spacing.regular)
        } footer: {
            HStack {
                Spacer()
                Button("Cancel", action: onCancel)
                    .sheetSecondaryAction()
                    .keyboardShortcut(.cancelAction)
                    .axLeaf("VoiceLicence.Button.Cancel")
                Button("Agree and Download", action: onAgree)
                    .sheetPrimaryAction()
                    .keyboardShortcut(.defaultAction)
                    .axLeaf("VoiceLicence.Button.Agree")
            }
        }
        .sheetSize(width: 480, minHeight: 300, maxHeight: 460)
        .footerHasCancel()
        .axBranch("VoiceLicence")
    }

    private func restriction(_ text: LocalizedStringKey) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: DS.Spacing.small) {
            Text(verbatim: "•")
            Text(text).fixedSize(horizontal: false, vertical: true)
        }
        .font(DS.Font.body)
        .foregroundStyle(DS.Color.primaryText)
    }
}

private struct VoiceAcknowledgementModifier: ViewModifier {
    let yieldsToChooser: Bool
    @Environment(AppModel.self) private var model

    func body(content: Content) -> some View {
        let board = model.voiceDownloads
        content.sheet(item: Binding(
            get: { yieldsToChooser && model.readAloud.voicePrompt != nil ? nil : board.acknowledgement },
            set: { if $0 == nil { board.acknowledgement = nil } }
        )) { _ in
            SupertonicAcknowledgementSheet(
                onAgree: { model.answerVoiceAcknowledgement(accept: true) },
                onCancel: { model.answerVoiceAcknowledgement(accept: false) }
            )
        }
    }
}

extension View {
    /// The chooser and the Settings pane both show the licence sheet; the pane stands aside while a chooser is open.
    func voiceAcknowledgementSheet(yieldsToChooser: Bool = false) -> some View {
        modifier(VoiceAcknowledgementModifier(yieldsToChooser: yieldsToChooser))
    }
}
