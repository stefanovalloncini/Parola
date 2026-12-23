import SwiftUI
import ParolaCore

struct SummaryOptionsPopover: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        @Bindable var settings = model.settings
        Form {
            Section {
                stylePicker(selection: $settings.summaryOptions.style)
            } footer: {
                if let note = styleNote(settings.summaryOptions.style) { Text(note) }
            }
            Section {
                toggle("Include timestamps", isOn: $settings.summaryOptions.includeTimestamps, leaf: "Summary.Toggle.IncludeTimestamps")
                toggle("Include speakers", isOn: hasOwnLayout ? .constant(true) : $settings.summaryOptions.includeSpeakers, leaf: "Summary.Toggle.IncludeSpeakers")
                    .disabled(hasOwnLayout)
                toggle("Summarize automatically", isOn: $settings.autostartSummary, leaf: "Summary.Toggle.Autostart")
            }
            Section {
                toggle("Organize into sections", isOn: $settings.summaryOptions.sections, leaf: "Summary.Toggle.Sections")
                    .disabled(hasOwnLayout)
                toggle("Bullet points", isOn: $settings.summaryOptions.bulletPoints, leaf: "Summary.Toggle.BulletPoints")
                    .disabled(hasOwnLayout)
                toggle("Action items", isOn: $settings.summaryOptions.actionItems, leaf: "Summary.Toggle.ActionItems")
                toggle("Key points only", isOn: $settings.summaryOptions.keyPointsOnly, leaf: "Summary.Toggle.KeyPointsOnly")
                    .disabled(hasOwnLayout)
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

    /// Meeting always reads who speaks and writes the same sections, so the switches for those say nothing about it.
    private var hasOwnLayout: Bool { model.settings.summaryOptions.style == .meeting }

    private func stylePicker(selection: Binding<SummaryOptions.Style>) -> some View {
        Picker("Style", selection: selection) {
            Text("Standard").tag(SummaryOptions.Style.standard)
            Text("Meeting").tag(SummaryOptions.Style.meeting)
            Text("Automatic").tag(SummaryOptions.Style.automatic)
        }
        .pickerStyle(.menu)
        .axLeaf("Summary.Picker.Style")
    }

    private func styleNote(_ style: SummaryOptions.Style) -> LocalizedStringKey? {
        switch style {
        case .standard: nil
        case .meeting: "Decisions, open points, and who does what by when. This style sets the dimmed options itself."
        case .automatic: "Meeting for recorded meetings with two or more people, Standard for the rest."
        }
    }

    private func toggle(_ title: LocalizedStringKey, isOn: Binding<Bool>, leaf: String) -> some View {
        Toggle(isOn: isOn) { OptionName(title: title) }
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

/// A form leaves a switch's name at full strength when the switch is off limits, so the name dims itself.
private struct OptionName: View {
    @Environment(\.isEnabled) private var isEnabled
    let title: LocalizedStringKey

    var body: some View {
        Text(title)
            .opacity(isEnabled ? 1 : DS.Opacity.disabled)
    }
}
