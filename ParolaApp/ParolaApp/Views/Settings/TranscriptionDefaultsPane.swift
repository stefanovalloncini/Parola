import SwiftUI
import ParolaCore

struct TranscriptionDefaultsPane: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        return SettingsForm {
            Section {
                SettingRow("Default model",
                           description: "Applies to every new transcription. Dictation follows it too, unless you pick a model for dictation. The model picker on the Library page edits this same setting.") {
                    ModelPickerView(leaf: "TranscriptionDefaults.Picker.Model")
                }
                SettingRow("Default language",
                           description: "Auto detects the language from the audio with Whisper models. Pick one when the audio language is known.") {
                    DefaultLanguagePicker(leaf: "TranscriptionDefaults.Picker.Language")
                        .disabled(model.selectedModelCapabilities.supportedLanguages.isEnglishOnly)
                }
                SettingRow("Word timestamps",
                           description: "Records when each word starts and ends, so the word highlight and a click on a word land exactly. Transcribing takes longer.") {
                    Toggle("", isOn: $model.wordTimestamps).labelsHidden()
                        .axLeaf("TranscriptionDefaults.Toggle.WordTimestamps")
                }
                SettingRow("Remove hesitations",
                           description: "Drops “um” and “uh” (“eh” and “ehm” in Italian) from new transcripts, with their word timings. Words such as “like” and “so” stay.") {
                    Toggle("", isOn: $model.removeHesitations).labelsHidden()
                        .axLeaf("TranscriptionDefaults.Toggle.RemoveHesitations")
                }
                SettingRow("Detect speakers",
                           description: "Splits the transcript by speaker, so each one can be named. Slower, and loads a second model the first time.") {
                    Toggle("", isOn: $model.diarize).labelsHidden()
                        .axLeaf("TranscriptionDefaults.Toggle.Diarize")
                }
                ForEach(SpeakerDetectionKind.allCases, id: \.self) { kind in
                    SettingRow(Self.title(of: kind), description: Self.note(of: kind)) {
                        Toggle(Self.title(of: kind), isOn: speakerDetectionBinding(kind)).labelsHidden()
                            .axLeaf("TranscriptionDefaults.Toggle.Diarize.\(kind.rawValue)")
                    }
                }
            } footer: {
                VStack(alignment: .leading, spacing: DS.Spacing.hair) {
                    if let warning = model.languageMismatchWarning {
                        SettingsWarning(warning)
                            .axLeaf("TranscriptionDefaults.Label.LanguageWarning")
                    }
                    if let notice = model.englishOnlyAutoNotice {
                        SettingsWarning(notice)
                            .axLeaf("TranscriptionDefaults.Label.EnglishOnlyAutoNotice")
                    }
                    if let warning = model.diarizeMismatchWarning {
                        SettingsWarning(warning)
                            .axLeaf("TranscriptionDefaults.Label.DiarizeWarning")
                    }
                    Text("The Library page shows these same settings; a change in either place persists.")
                        .foregroundStyle(.secondary)
                }
                .fixedSize(horizontal: false, vertical: true)
            }

            SettingsSection("Custom vocabulary") {
                VStack(alignment: .leading, spacing: 8) {
                    TextField("Custom vocabulary", text: $model.initialPrompt,
                              prompt: Text("Names or jargon, comma-separated"), axis: .vertical)
                        .labelsHidden()
                        .lineLimit(2...6)
                        .textFieldStyle(.roundedBorder)
                        .axLeaf("TranscriptionDefaults.TextField.InitialPrompt")
                    Text("A short list of names or jargon helps Whisper get unusual words right. Other engines ignore it.")
                        .font(DS.Font.secondary)
                        .foregroundStyle(DS.Color.secondaryText)
                }
            }

            SettingsSection("Playback") {
                SettingRow("Pause when app is hidden",
                           description: "Pauses the player when you switch to another app.") {
                    Toggle("", isOn: $model.pausePlayerOnAppHidden).labelsHidden()
                        .axLeaf("Playback.Toggle.PauseOnHidden")
                }
            }

            SettingsSection("Advanced") {
                SettingRow("Cut long recordings at pauses",
                           description: "Whisper transcribes the stretches between pauses side by side, which is faster. Off, it reads the recording in 30-second windows, one after another. Live text and other engines ignore it.") {
                    Toggle("", isOn: $model.whisperChunksAtPauses).labelsHidden()
                        .axLeaf("TranscriptionDefaults.Toggle.ChunksAtPauses")
                }
            }

            ResetPaneButton(scope: .transcriptionDefaults)
        }
    }

    private func speakerDetectionBinding(_ kind: SpeakerDetectionKind) -> Binding<Bool> {
        Binding(get: { model.detectsSpeakers(in: kind) }, set: { model.setDetectsSpeakers($0, in: kind) })
    }

    static func note(of kind: SpeakerDetectionKind) -> LocalizedStringKey? {
        kind == .files ? "Each one follows Detect speakers until you change it. Meetings count as app and system audio." : nil
    }

    static func title(of kind: SpeakerDetectionKind) -> LocalizedStringKey {
        switch kind {
        case .files: "Files and links"
        case .microphone: "Microphone recordings"
        case .systemAudio: "App and system audio recordings"
        }
    }
}

