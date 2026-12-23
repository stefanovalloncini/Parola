import SwiftUI
import ParolaCore

struct TranscriptionDefaultsPane: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var settings = model.settings
        return SettingsForm {
            Section {
                SettingRow("Default model",
                           description: "For every new file, recording and link.") {
                    ModelPickerView(leaf: "TranscriptionDefaults.Picker.Model")
                }
                .help("Dictation follows it too, unless you pick a model for dictation.")
                SettingRow("Default language",
                           description: "With Whisper, “Auto-detect” recognizes it from the audio. Pick the language when you know it.") {
                    DefaultLanguagePicker(leaf: "TranscriptionDefaults.Picker.Language")
                        .disabled(model.selectedModelCapabilities.supportedLanguages.isEnglishOnly)
                }
                SettingRowGroup {
                    SettingRow("Detect speakers",
                               description: "Splits the transcript by who is speaking, so you can name each one. Transcribing takes longer.") {
                        Toggle("", isOn: $settings.diarize).labelsHidden()
                            .axLeaf("TranscriptionDefaults.Toggle.Diarize")
                    }
                } children: {
                    ForEach(SpeakerDetectionKind.allCases, id: \.self) { kind in
                        SettingRow(Self.title(of: kind), description: Self.note(of: kind)) {
                            Toggle(Self.title(of: kind), isOn: speakerDetectionBinding(kind)).labelsHidden()
                                .axLeaf("TranscriptionDefaults.Toggle.Diarize.\(kind.rawValue)")
                        }
                    }
                }
                SettingRow("Word timestamps",
                           description: "Makes the word highlight and a click on a word exact. Transcribing takes longer.") {
                    Toggle("", isOn: $settings.wordTimestamps).labelsHidden()
                        .axLeaf("TranscriptionDefaults.Toggle.WordTimestamps")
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
                    Text("The Library page shows these same settings. You can change them in either place.")
                        .foregroundStyle(.secondary)
                }
                .fixedSize(horizontal: false, vertical: true)
            }

            SettingsSection("Custom vocabulary") {
                VStack(alignment: .leading, spacing: 8) {
                    TextField("Custom vocabulary", text: $settings.initialPrompt,
                              prompt: Text("Names or jargon, comma-separated"), axis: .vertical)
                        .labelsHidden()
                        .lineLimit(2...6)
                        .textFieldStyle(.roundedBorder)
                        .axLeaf("TranscriptionDefaults.TextField.InitialPrompt")
                    Text("Names and terms Whisper should get right. With other models, add them to Words.")
                        .font(DS.Font.secondary)
                        .foregroundStyle(DS.Color.secondaryText)
                }
            }

            SettingsSection("Cleanup") {
                SettingRow("Remove hesitations",
                           description: "Leaves out “um” and “uh”. Words such as “like” and “so” stay.") {
                    Toggle("", isOn: $settings.removeHesitations).labelsHidden()
                        .axLeaf("TranscriptionDefaults.Toggle.RemoveHesitations")
                }
                SettingRow("Join sentences",
                           description: "Whisper sometimes breaks a line in the middle of a sentence. This puts the pieces together.") {
                    Toggle("", isOn: $settings.joinsSentences).labelsHidden()
                        .axLeaf("TranscriptionDefaults.Toggle.JoinSentences")
                }
                SettingRow("Remove repeated lines",
                           description: "Leaves out lines the model writes over and over, or makes up over silence.") {
                    Toggle("", isOn: $settings.removesRepeatedLines).labelsHidden()
                        .axLeaf("TranscriptionDefaults.Toggle.RemoveRepeatedLines")
                }
                SettingRow("Remove leading dashes",
                           description: "The dash a model writes where the speaker changes. One you type yourself stays.") {
                    Toggle("", isOn: $settings.removesLeadingDashes).labelsHidden()
                        .axLeaf("TranscriptionDefaults.Toggle.RemoveLeadingDashes")
                }
                SettingRow("Maximum segment length",
                           description: "Splits longer ones at the end of a sentence or a pause, for shorter lines and subtitles.") {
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

            SettingsSection("Playback") {
                SettingRow("Pause when app is hidden",
                           description: "Pauses the player when you switch to another app.") {
                    Toggle("", isOn: $settings.pausePlayerOnAppHidden).labelsHidden()
                        .axLeaf("Playback.Toggle.PauseOnHidden")
                }
            }

            SettingsSection {
                SettingsFold("Advanced, for Whisper models", leaf: "TranscriptionDefaults.Fold.Advanced") {
                    SettingRow("Cut long recordings at pauses",
                               description: "Transcribes the stretches between pauses side by side, which is faster.") {
                        Toggle("", isOn: $settings.whisperChunksAtPauses).labelsHidden()
                            .axLeaf("TranscriptionDefaults.Toggle.ChunksAtPauses")
                    }
                    .help("Off, Whisper reads the recording in 30-second windows, one after another. Live text ignores it.")
                    SettingRow("Temperature",
                               description: "At 0, the standard, Whisper writes the likeliest words. Higher values let it guess more freely.") {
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
                    .help("A passage that comes out repetitive or unsure is decoded again, 0.2 higher each time, up to 1.")
                    SettingRow("Words to choose from",
                               description: "Above temperature 0, Whisper picks each word from this many of the likeliest. The standard is 5.") {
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
                    .help("Retries run above 0, so this counts for them even when Temperature is 0.")
                }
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

