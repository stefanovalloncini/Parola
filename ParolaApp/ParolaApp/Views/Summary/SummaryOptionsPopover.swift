import SwiftUI
import ParolaCore

struct SummaryOptionsPopover: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        @Bindable var settings = model.settings
        Form {
            Section {
                toggle("Include timestamps", isOn: $settings.summaryOptions.includeTimestamps, leaf: "Summary.Toggle.IncludeTimestamps")
                toggle("Include speakers", isOn: $settings.summaryOptions.includeSpeakers, leaf: "Summary.Toggle.IncludeSpeakers")
                toggle("Summarize automatically", isOn: $settings.autostartSummary, leaf: "Summary.Toggle.Autostart")
            }
            Section {
                toggle("Organize into sections", isOn: $settings.summaryOptions.sections, leaf: "Summary.Toggle.Sections")
                toggle("Bullet points", isOn: $settings.summaryOptions.bulletPoints, leaf: "Summary.Toggle.BulletPoints")
                toggle("Action items", isOn: $settings.summaryOptions.actionItems, leaf: "Summary.Toggle.ActionItems")
                toggle("Key points only", isOn: $settings.summaryOptions.keyPointsOnly, leaf: "Summary.Toggle.KeyPointsOnly")
            }
            Section {
                languagePicker(selection: $settings.summaryOptions.outputLanguage)
            }
            Section("Custom instructions") {
                customPromptEditor
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .frame(width: DS.Layout.popoverMaxWidth)
        .fixedSize(horizontal: false, vertical: true)
        .safeAreaInset(edge: .bottom, spacing: 0) { footer }
        .modifier(PopoverEscape())
    }

    private func toggle(_ title: LocalizedStringKey, isOn: Binding<Bool>, leaf: String) -> some View {
        Toggle(title, isOn: isOn)
            .axLeaf(leaf)
    }

    private func languagePicker(selection: Binding<String?>) -> some View {
        Picker("Output language", selection: selection) {
            Text("Transcript language").tag(String?.none)
            ForEach(SupportedLanguages.codes, id: \.self) { code in
                Text(SupportedLanguages.displayName(for: code)).tag(String?.some(code))
            }
        }
        .pickerStyle(.menu)
        .axLeaf("Summary.Picker.Language")
    }

    private var customPromptEditor: some View {
        TextEditor(text: customPromptBinding)
            .font(DS.Font.body)
            .frame(height: 80)
            .scrollContentBackground(.hidden)
            .accessibilityLabel("Custom instructions")
            .axLeaf("Summary.TextEditor.CustomPrompt")
    }

    private var footer: some View {
        HStack {
            Spacer()
            Button(model.transcript?.summary == nil ? String(localized: "Summarize") : String(localized: "Regenerate")) {
                model.summariseTranscript()
                dismiss()
            }
            .buttonStyle(.borderedProminent)
            .keyboardShortcut(.defaultAction)
            .disabled(!canRun)
            .axLeaf("Summary.Button.Regenerate")
        }
        .padding(DS.Layout.popoverPadding)
    }

    private var canRun: Bool {
        model.transcript != nil && !model.isSummarising && model.isAIAvailable(for: .summary)
    }

    private var customPromptBinding: Binding<String> {
        Binding(
            get: { model.settings.summaryOptions.customPrompt ?? "" },
            set: { model.settings.summaryOptions.customPrompt = $0.isEmpty ? nil : $0 }
        )
    }
}
