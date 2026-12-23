import SwiftUI
import ParolaCore

struct PeoplePane: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var settings = model.settings
        return SettingsForm {
            Section {
                PeopleDirectoryList(inForm: true)
            } footer: {
                Text("A person keeps one name and one color in every transcript. Renaming or merging changes them everywhere.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            SettingsSection {
                SettingRow("Show most used people in the sidebar",
                           description: "The five you name most. Click one to see only their transcripts.") {
                    Toggle("", isOn: $settings.showMostUsedPeople).labelsHidden()
                        .axLeaf("People.Toggle.ShowInSidebar")
                }
                if model.aiEnabled {
                    SettingRow("Suggest names from the conversation",
                               description: "When a speaker says their name or is called by it, Parola offers that name. Nobody is named until you choose Use.") {
                        Toggle("", isOn: $settings.suggestsSpeakerNames).labelsHidden()
                            .axLeaf("People.Toggle.SuggestNames")
                    }
                    .help("Runs once a transcription finishes, and only while the Summary model stays on this Mac.")
                }
                SettingRow("Detect speakers",
                           description: "This setting is in Transcription Defaults.") {
                    Button("Open Transcription Defaults") {
                        model.settingsPane = SettingsRoute.transcriptionDefaults.rawValue
                    }
                    .axLeaf("People.Button.TranscriptionDefaults")
                }
            }

            VoiceRecognitionSection()

            ResetPaneButton(scope: .people)
        }
    }
}
