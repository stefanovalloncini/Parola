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
        return VStack(alignment: .leading, spacing: DS.Spacing.regular) {
            optionRow("Font size") {
                Picker("", selection: $settings.burnFontSizeRaw) {
                    ForEach(BurnFontSize.allCases) { size in
                        Text(size.displayName).tag(size.rawValue)
                    }
                }
                .pickerStyle(.segmented)
                .frame(width: 220)
                .axLeaf("BurnStyle.Picker.FontSize")
            }

            optionRow("Text color") {
                Picker("", selection: $settings.burnTextColorRaw) {
                    ForEach(BurnTextColor.allCases) { color in
                        Text(color.displayName).tag(color.rawValue)
                    }
                }
                .pickerStyle(.segmented)
                .frame(width: 220)
                .axLeaf("BurnStyle.Picker.TextColor")
            }

            optionRow("BurnStyle.Outline") {
                Toggle("", isOn: $settings.burnOutline)
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .tint(DS.Color.accent)
                    .axLeaf("BurnStyle.Toggle.Outline")
            }

            if let note = PersonalDataHider(model).notHiddenNote {
                SettingsWarning(note)
                    .font(DS.Font.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .axLeaf("BurnStyle.Text.NotHidden")
            }
        }
        .padding(DS.Spacing.regular)
    }

    private func optionRow(_ title: LocalizedStringKey, @ViewBuilder control: () -> some View) -> some View {
        HStack {
            Text(title)
                .font(DS.Font.body)
                .foregroundStyle(DS.Color.primaryText)
            Spacer()
            control()
                .labelsHidden()
        }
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
