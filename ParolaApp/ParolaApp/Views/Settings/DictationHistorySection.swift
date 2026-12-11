import ParolaDictation
import SwiftUI

/// Outside the pane's dictation-off group, so the history can be cleared or turned off while dictation is.
struct DictationHistorySection: View {
    @Environment(AppModel.self) private var model
    @State private var confirmingOff = false
    @State private var confirmingClear = false

    private var managedOff: Bool { model.managedConfiguration.disableDictationHistory }
    private var count: Int { model.dictationHistory.records.count }

    var body: some View {
        @Bindable var settings = model.settings
        return Group {
            SettingsSection("History") {
                SettingRow(
                    "Keep dictation history",
                    description: "Keeps each dictation on this Mac so you can find it again in Dictations. Dictations into password fields are never kept."
                ) {
                    Toggle("", isOn: enabledBinding).labelsHidden()
                        .axLeaf("Dictation.Toggle.KeepHistory")
                }
                SettingRow("Keep for", description: "Older dictations are deleted.") {
                    Picker("", selection: $settings.dictationHistoryRetentionRaw) {
                        ForEach(DictationHistoryRetention.allCases, id: \.rawValue) { retention in
                            Text(verbatim: retention.pickerTitle).tag(retention.rawValue)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .frame(width: 200, alignment: .trailing)
                    .disabled(!model.settings.dictationHistoryEnabled)
                    .axLeaf("Dictation.Picker.KeepFor")
                }
                SettingRow("Keep audio", description: "Keeps each recording for 7 days so you can transcribe it again.") {
                    Toggle("", isOn: $settings.dictationHistoryKeepsAudio).labelsHidden()
                        .disabled(!model.settings.dictationHistoryEnabled)
                        .axLeaf("Dictation.Toggle.KeepAudio")
                }
                SettingRow("Dictations") {
                    HStack(spacing: DS.Spacing.small) {
                        Button("Show Dictations") { model.openDictationHistory() }
                            .disabled(!model.settings.dictationHistoryEnabled)
                            .axLeaf("Dictation.Button.ShowDictations")
                        Button("Clear History…") { confirmingClear = true }
                            .disabled(count == 0)
                            .axLeaf("Dictation.Button.ClearHistory")
                    }
                }
            }
            .disabled(managedOff)
            if managedOff {
                SettingHelper(text: "Your organization turned off dictation history.")
            }
        }
        .confirmationDialog("Turn off dictation history?", isPresented: $confirmingOff) {
            Button("Turn Off", role: .destructive) { model.settings.dictationHistoryEnabled = false }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The \(count) dictations on this Mac are deleted, and new ones aren't kept.")
        }
        .confirmationDialog("Clear dictation history?", isPresented: $confirmingClear) {
            Button("Clear History", role: .destructive) { model.clearDictationHistory() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The \(count) dictations on this Mac and their recordings are deleted. This can't be undone.")
        }
    }

    private var enabledBinding: Binding<Bool> {
        Binding(
            get: { model.settings.dictationHistoryEnabled && !managedOff },
            set: { on in
                if !on, count > 0 {
                    confirmingOff = true
                } else {
                    model.settings.dictationHistoryEnabled = on
                }
            }
        )
    }
}
