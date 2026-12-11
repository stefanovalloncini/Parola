import SwiftUI
import ParolaCore

/// People ▸ Voice Recognition. Off, it keeps only the switch, its line and, while voices are stored, Forget All Voices.
struct VoiceRecognitionSection: View {
    @Environment(AppModel.self) private var model
    @State private var confirmingForgetAll = false

    var body: some View {
        @Bindable var settings = model.settings
        return SettingsSection("Voice Recognition") {
            SettingRow("Recognize people by voice",
                       description: "When you name a speaker, Parola learns their voice and names them in later transcripts. Voices stay on this Mac.") {
                Toggle("", isOn: $settings.voiceRecognitionEnabled).labelsHidden()
                    .axLeaf("People.Toggle.VoiceRecognition")
            }
            if model.settings.voiceRecognitionEnabled {
                LearnVoicesRow()
            }
            if !model.peopleWithVoice.isEmpty {
                LabeledContent {
                    Button("Forget All Voices…", role: .destructive) { confirmingForgetAll = true }
                        .axLeaf("People.Button.ForgetAllVoices")
                } label: {
                    Text("Learned voices")
                    Text("\(model.peopleWithVoice.count) people")
                }
            }
            if model.voiceStoreProblem != nil {
                SettingsWarning(String(localized: "Parola couldn't read the voices file, so the voices in it aren't used."))
                    .axLeaf("People.Text.VoiceStoreProblem")
            }
        }
        .confirmationDialog("Forget all voices?", isPresented: $confirmingForgetAll, titleVisibility: .visible) {
            Button("Forget All Voices", role: .destructive) { Task { await model.forgetAllVoices() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Parola deletes every voice it has learned. Names and transcripts stay as they are.")
        }
    }
}

/// Learn Voices from My Transcripts: the button, its progress and Stop while it runs, and one line on how it went.
private struct LearnVoicesRow: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        LabeledContent {
            if case .running(let done, let total, _) = model.voiceLearning {
                HStack(spacing: DS.Spacing.small) {
                    ProgressView(value: Double(done), total: Double(max(total, 1)))
                        .frame(width: 120)
                        .accessibilityLabel(Text("Earlier transcripts"))
                    Button("Stop") { model.cancelLearningVoices() }
                        .axLeaf("People.Button.StopLearningVoices")
                }
            } else {
                Button("Learn Voices from My Transcripts") { model.learnVoicesFromLibrary() }
                    .axLeaf("People.Button.LearnVoices")
            }
        } label: {
            Text("Earlier transcripts")
            status
        }
    }

    @ViewBuilder private var status: some View {
        switch model.voiceLearning {
        case .running(_, 0, _):
            explanation
        case .running(let done, let total, _):
            Text("Transcript \(min(done + 1, total)) of \(total)")
        case .modelUnavailable:
            unavailable
        case .finished(let learned) where !model.voiceModelUnavailable:
            if learned > 0 {
                Text("Parola learned the voices of \(learned) speakers.")
            } else {
                Text("No new voices learned.")
            }
        case .idle where !model.voiceModelUnavailable:
            explanation
        case .idle, .finished:
            unavailable
        }
    }

    private var explanation: some View {
        Text("Learns the voices of speakers you have already named, in transcripts that still have their audio.")
    }

    private var unavailable: some View {
        Group {
            if model.managedConfiguration.disableModelDownloads {
                Text("Parola can't download the voice model: your organization has turned off model downloads.")
            } else {
                Text("Parola couldn't download the voice model. Check your connection and the free space for models, then try again.")
            }
        }
        .foregroundStyle(DS.Color.warningText)
        .axLeaf("People.Text.VoiceModelUnavailable")
    }
}
