import SwiftUI
import ParolaCore

struct BurnStyleSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        SheetFrame(
            title: "Burn subtitles into video",
            onClose: { dismiss() },
            content: { contentBody },
            footer: { footerBody }
        )
        .sheetDescription(Text("Captions are rendered permanently into a copy of the video."))
        .footerHasCancel()
    }

    private var contentBody: some View {
        @Bindable var settings = model.settings
        return SettingsForm {
            Section {
                SettingRow("Font size") {
                    Picker("Font size", selection: $settings.burnFontSizeRaw) {
                        ForEach(BurnFontSize.allCases) { size in
                            Text(size.displayName).tag(size.rawValue)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .fixedSize()
                    .axLeaf("BurnStyle.Picker.FontSize")
                }
                SettingRow("Text color") {
                    Picker("Text color", selection: $settings.burnTextColorRaw) {
                        ForEach(BurnTextColor.allCases) { color in
                            Text(color.displayName).tag(color.rawValue)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .fixedSize()
                    .axLeaf("BurnStyle.Picker.TextColor")
                }
                Toggle("BurnStyle.Outline", isOn: $settings.burnOutline)
                    .axLeaf("BurnStyle.Toggle.Outline")
            } footer: {
                if let note = PersonalDataHider(model).notHiddenNote {
                    SettingsWarning(note)
                        .font(DS.Font.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .axLeaf("BurnStyle.Text.NotHidden")
                }
            }
        }
        .sheetForm()
    }

    private var footerBody: some View {
        HStack(spacing: DS.Spacing.small) {
            Spacer()

            Button("Cancel") { dismiss() }
                .sheetSecondaryAction()
                .keyboardShortcut(.cancelAction)
                .axLeaf("BurnStyle.Button.Cancel")

            Button("Choose Video…") {
                dismiss()
                model.burn.burnSubtitlesIntoVideo()
            }
            .sheetPrimaryAction()
            .keyboardShortcut(.defaultAction)
            .axLeaf("BurnStyle.Button.ChooseVideo")
        }
    }
}
