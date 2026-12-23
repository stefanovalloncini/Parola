import SwiftUI
import ParolaCore

struct AdvancedPane: View {
    @Environment(AppModel.self) private var model
    @State private var resetAllConfirming = false
    @State private var transferFailure: SettingsTransferFailure?

    var body: some View {
        SettingsForm {
            SettingsSection("Your settings") {
                SettingRow("Settings file",
                           description: "Save your settings to a file, or bring back the ones in a file. Models and your own prompts aren't in it.") {
                    HStack(spacing: 8) {
                        Button("Export…") {
                            Task { transferFailure = await SettingsExportService.exportSettings(using: model.filePicker) }
                        }
                        .accessibilityLabel("Export Settings…")
                        .axLeaf("Advanced.Button.ExportSettings")
                        Button("Import…") {
                            Task { transferFailure = await SettingsExportService.importSettings(using: model.filePicker) }
                        }
                        .accessibilityLabel("Import Settings…")
                        .axLeaf("Advanced.Button.ImportSettings")
                    }
                }
                .alert(
                    transferFailure?.operation == .export ? Text("Couldn't export settings") : Text("Couldn't import settings"),
                    isPresented: Binding(
                        get: { transferFailure != nil },
                        set: { if !$0 { transferFailure = nil } }
                    ),
                    presenting: transferFailure
                ) { _ in
                    Button("OK") {}
                } message: { failure in
                    Text(failure.message)
                }
                SettingRow("All settings",
                           description: "Returns every setting to its default and deletes your rules, snippets and services. Your library and models stay.") {
                    Button("Reset All Settings…", role: .destructive) {
                        resetAllConfirming = true
                    }
                    .axLeaf("Advanced.Button.ResetAll")
                }
            }

            DiagnosticsSection()
        }
        .confirmationDialog(
            "Reset every Parola setting?",
            isPresented: $resetAllConfirming,
            titleVisibility: .visible
        ) {
            Button("Reset", role: .destructive) {
                model.forgetAIServiceKeys()
                SettingsResetService.resetAll()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(verbatim: Self.resetAllMessage())
        }
    }

    nonisolated static func resetAllMessage(bundle: Bundle = .main) -> String {
        String(
            localized: "Every Settings pane returns to its defaults. This also deletes your watched folders, rules, snippets, export presets, Send To destinations, per-app dictation settings, and AI services with their API keys. Library entries, models, custom prompts, and the Supertonic license acknowledgement are kept.",
            bundle: bundle
        )
    }
}
