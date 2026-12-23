import SwiftUI

/// Shown once, the first time a service outside this Mac is saved or picked.
struct RemoteAIAcknowledgementSheet: View {
    let serviceName: String
    let onAccept: () -> Void
    let onCancel: () -> Void
    @Environment(AppModel.self) private var model: AppModel?

    var body: some View {
        SheetFrame(
            title: "Transcripts leave this Mac",
            onClose: onCancel
        ) {
            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: DS.Spacing.regular) {
                    Text(explanation)
                        .font(DS.Font.body)
                        .foregroundStyle(DS.Color.primaryText)
                        .fixedSize(horizontal: false, vertical: true)
                    Text("Apple Intelligence stays on this Mac. You can switch back to it at any time.")
                        .font(DS.Font.secondary)
                        .foregroundStyle(DS.Color.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(DS.Spacing.regular)
                if let model { personalData(model) }
            }
        } footer: {
            HStack {
                Spacer()
                Button("Cancel", action: onCancel)
                    .sheetSecondaryAction()
                    .keyboardShortcut(.cancelAction)
                    .axLeaf("AIServices.Button.CancelAcknowledge")
                Button("I understand", action: onAccept)
                    .sheetPrimaryAction()
                    .keyboardShortcut(.defaultAction)
                    .axLeaf("AIServices.Button.Acknowledge")
            }
        }
        .sheetSize(width: 480, minHeight: 200, maxHeight: 440)
        .footerHasCancel()
    }

    private func personalData(_ model: AppModel) -> some View {
        SettingsForm {
            Section {
                OnlinePersonalDataToggle(
                    leaf: "AIServices.Toggle.HidePersonalData", settings: model.settings, isManaged: PersonalDataHider(model).isOnlineManaged
                )
            } footer: {
                Text("Replaces names, numbers and addresses before the text goes out, and puts them back in the answer on this Mac. Some can be missed. The audio of a file transcribed online goes out as it is, with every voice; your vocabulary stays here.")
                    .font(DS.Font.secondary)
                    .foregroundStyle(DS.Color.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .sheetFormUnderList()
    }

    private var explanation: String {
        guard !serviceName.isEmpty else {
            return String(localized: "The text of the transcript is sent to the service you picked, and is handled under that provider's terms.")
        }
        return String(localized: "The text of the transcript is sent to \(serviceName), and is handled under that provider's terms.")
    }
}
