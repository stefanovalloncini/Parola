import SwiftUI
import ParolaCore

struct TranscriptionDefaultsPane: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var settings = model.settings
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
                    Toggle("", isOn: $settings.wordTimestamps).labelsHidden()
                        .axLeaf("TranscriptionDefaults.Toggle.WordTimestamps")
                }
                SettingRow("Detect speakers",
                           description: "Splits the transcript by speaker, so each one can be named. Slower, and loads a second model the first time.") {
                    Toggle("", isOn: $settings.diarize).labelsHidden()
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
                    if let notice = model.cloudTranscriptionNotice {
                        Text(verbatim: notice)
                            .axLeaf("TranscriptionDefaults.Label.OnlineService")
                    }
                    if let note = model.cloudTranscriptionScopeNote {
                        Text(verbatim: note)
                            .foregroundStyle(.secondary)
                    }
                    if let fallback = model.cloudTranscriptionFallbackNotice {
                        SettingsWarning(fallback)
                            .axLeaf("TranscriptionDefaults.Label.OnlineServiceFallback")
                    }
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

            SettingsSection("Cleanup") {
                SettingRow("Remove hesitations",
                           description: "Drops “um” and “uh” (“eh” and “ehm” in Italian) from new transcripts, with their word timings. Words such as “like” and “so” stay.") {
                    Toggle("", isOn: $settings.removeHesitations).labelsHidden()
                        .axLeaf("TranscriptionDefaults.Toggle.RemoveHesitations")
                }
                SettingRow("Join sentences",
                           description: "Joins the pieces a Whisper model cuts mid-sentence back into whole sentences. Other engines write whole sentences already.") {
                    Toggle("", isOn: $settings.joinsSentences).labelsHidden()
                        .axLeaf("TranscriptionDefaults.Toggle.JoinSentences")
                }
                SettingRow("Remove repeated lines",
                           description: "Drops lines the model repeats in a loop or makes up over silence, such as a subtitle credit.") {
                    Toggle("", isOn: $settings.removesRepeatedLines).labelsHidden()
                        .axLeaf("TranscriptionDefaults.Toggle.RemoveRepeatedLines")
                }
                SettingRow("Remove leading dashes",
                           description: "Takes the dash off lines that start with “- ”, which a model writes where the speaker changes. A dash you type in a segment stays.") {
                    Toggle("", isOn: $settings.removesLeadingDashes).labelsHidden()
                        .axLeaf("TranscriptionDefaults.Toggle.RemoveLeadingDashes")
                }
                SettingRow("Maximum segment length",
                           description: "Splits a longer segment at a sentence end or a pause, so the transcript and its subtitles get shorter lines.") {
                    Picker("", selection: $settings.maximumSegmentLength) {
                        ForEach(UserSettings.segmentLengthChoices, id: \.self) { length in
                            if length == 0 {
                                Text("No limit").tag(length)
                            } else {
                                Text("\(length) characters").tag(length)
                            }
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .frame(width: 160, alignment: .trailing)
                    .axLeaf("TranscriptionDefaults.Picker.MaximumSegmentLength")
                }
            }

            SettingHelper(text: "These apply to new transcripts. Transcribe Again applies them to one you already have.")

            SettingsSection("Custom vocabulary") {
                VStack(alignment: .leading, spacing: 8) {
                    TextField("Custom vocabulary", text: $settings.initialPrompt,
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
                    Toggle("", isOn: $settings.pausePlayerOnAppHidden).labelsHidden()
                        .axLeaf("Playback.Toggle.PauseOnHidden")
                }
            }

            Section {
                SettingRow("Cut long recordings at pauses",
                           description: "Whisper transcribes the stretches between pauses side by side, which is faster. Off, it reads the recording in 30-second windows, one after another. Live text ignores it.") {
                    Toggle("", isOn: $settings.whisperChunksAtPauses).labelsHidden()
                        .axLeaf("TranscriptionDefaults.Toggle.ChunksAtPauses")
                }
                SettingRow("Temperature",
                           description: "At 0, the standard, Whisper always writes the likeliest words; higher values let it pick less likely ones. A passage that comes out repetitive or unsure is decoded again, 0.2 higher each time, up to 1.") {
                    Picker("", selection: $settings.whisperTemperature) {
                        ForEach(Self.temperatures, id: \.self) { value in
                            Text(verbatim: value.formatted(.number.precision(.fractionLength(0...1)))).tag(value)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .fixedSize()
                    .axLeaf("TranscriptionDefaults.Picker.Temperature")
                }
                SettingRow("Words to choose from",
                           description: "Above temperature 0, Whisper picks each word from this many of the likeliest. Retries run above 0, so this counts for them even when Temperature is 0. The standard is 5.") {
                    Picker("", selection: $settings.whisperSamplingCandidates) {
                        ForEach(Self.samplingCandidates, id: \.self) { count in
                            Text(verbatim: count.formatted()).tag(count)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .fixedSize()
                    .axLeaf("TranscriptionDefaults.Picker.SamplingCandidates")
                }
            } header: {
                Text("Advanced")
            } footer: {
                Text("These apply to Whisper models only.")
                    .foregroundStyle(.secondary)
            }

            ResetPaneButton(scope: .transcriptionDefaults)
        }
    }

    static let temperatures: [Double] = [0, 0.2, 0.4, 0.6, 0.8, 1]
    static let samplingCandidates = [1, 2, 3, 5, 10]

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

