import SwiftUI
import ParolaCore

struct PeoplePane: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var settings = model.settings
        return SettingsForm {
            SettingsSection {
                SettingRow("Detect speakers",
                           description: "Speaker detection is in Transcription Defaults, with the other settings for new transcriptions.") {
                    Button("Open Transcription Defaults") {
                        model.settingsPane = SettingsRoute.transcriptionDefaults.rawValue
                    }
                    .axLeaf("People.Button.TranscriptionDefaults")
                }
                SettingRow("Show most used people in the sidebar",
                           description: "Puts the five people you assign most under Library, each one a filter.") {
                    Toggle("", isOn: $settings.showMostUsedPeople).labelsHidden()
                        .axLeaf("People.Toggle.ShowInSidebar")
                }
                if model.aiEnabled {
                    SettingRow("Suggest names from the conversation",
                               description: "When a speaker says their name, or someone calls them by it, Parola offers that name under the speaker once a transcription finishes. This runs only while the Summary model stays on this Mac, and nobody is named until you choose Use.") {
                        Toggle("", isOn: $settings.suggestsSpeakerNames).labelsHidden()
                            .axLeaf("People.Toggle.SuggestNames")
                    }
                }
            }

            VoiceRecognitionSection()

            Section {
                PeopleDirectoryList(inForm: true)
            } footer: {
                Text("A person carries a colour and a name across every transcript they speak in. Renaming or merging rewrites the name in the transcripts that point at them.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            ResetPaneButton(scope: .people)
        }
    }
}
