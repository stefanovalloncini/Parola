import SwiftUI
import ParolaCore

struct GeneralPane: View {
    @Environment(AppModel.self) private var model
    @State private var launchAtLogin = false
    @State private var launchAtLoginError: String?
    @AppStorage(SettingKey.showTips.rawValue, store: DefaultsStore.current) private var showsTips = SettingKey.showTips.defaultBool
    @AppStorage(SettingKey.showTitlesInWidgets.rawValue, store: DefaultsStore.current)
    private var showsTitlesInWidgets = SettingKey.showTitlesInWidgets.defaultBool

    static func showsStreamMicrophoneRow(features: FeatureSet) -> Bool {
        features.isEnabled(.micRecording) || features.isEnabled(.dictation) || features.isEnabled(.liveCaptions)
    }

    static func streamDescription(recordingStopAction: RecordingStopAction, bundle: Bundle = .main) -> String {
        let base = String(
            localized: "With a Whisper or Parakeet model, text appears as you speak. Off, Parola records first and transcribes afterward.",
            bundle: bundle
        )
        guard recordingStopAction == .saveAudioOnly else { return base }
        return base + " " + String(localized: "Recordings ignore this while they save the audio only.", bundle: bundle)
    }

    static func title(ofRetentionDays days: Int, bundle: Bundle = .main) -> String {
        switch days {
        case 30: String(localized: "30 days", bundle: bundle)
        case 90: String(localized: "90 days", bundle: bundle)
        case 365: String(localized: "365 days", bundle: bundle)
        default: String(localized: "Never", bundle: bundle)
        }
    }

    var body: some View {
        @Bindable var audioRemoval = model.audioRemoval
        @Bindable var settings = model.settings
        return SettingsForm {
            SettingsSection("Startup") {
                SettingRow("Open at login",
                           descriptionVerbatim: launchAtLoginError ?? String(localized: "Opens Parola automatically when you sign in.")) {
                    Toggle("", isOn: Binding(get: { launchAtLogin }, set: { newValue in
                        let result = model.launchAtLogin.set(newValue)
                        launchAtLogin = result.isOn
                        launchAtLoginError = result.error
                    }))
                        .labelsHidden()
                        // SMAppService can change in System Settings while this pane is open;
                        // re-read on appearance.
                        .onAppear { launchAtLogin = model.launchAtLogin.isEnabled }
                        .axLeaf("General.Toggle.LaunchAtLogin")
                }
                SettingRow("Show Parola in",
                           description: "The menu bar gives quick access to recording and your latest transcripts.") {
                    Picker("", selection: $settings.appVisibilityMode) {
                        ForEach(AppVisibilityMode.allCases) { mode in
                            Text(mode.label).tag(mode)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .frame(width: 180, alignment: .trailing)
                    .axLeaf("General.Picker.AppVisibility")
                }
                .help("Without the Dock icon, Parola stays out of ⌘-Tab.")
            }

            SettingsSection("Recordings and files") {
                if Self.showsStreamMicrophoneRow(features: model.features) {
                    SettingRow("Show the words while you record",
                               descriptionVerbatim: Self.streamDescription(recordingStopAction: model.settings.recordingStopAction)) {
                        Toggle("", isOn: $settings.useStreaming).labelsHidden()
                            .axLeaf("General.Toggle.UseStreaming")
                    }
                    .help("With Parakeet, the full transcript follows when you stop. Other models write it only when you stop.")
                }
                SettingRow("When a file was already transcribed",
                           description: "A renamed copy counts as the same file. Among several files, “Ask me” skips it.") {
                    Picker("", selection: $settings.duplicateImportPolicy) {
                        ForEach(DuplicateImportPolicy.allCases) { policy in
                            Text(policy.label).tag(policy)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .frame(width: 180, alignment: .trailing)
                    .axLeaf("General.Picker.DuplicateImportPolicy")
                }
                if model.features.isEnabled(.batch) {
                    SettingRow("When you open several files",
                               description: "For files opened from Finder, the Dock or File ▸ Open.") {
                        Picker("", selection: $settings.severalFilesPolicy) {
                            ForEach(SeveralFilesPolicy.allCases) { policy in
                                Text(policy.label).tag(policy)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.menu)
                        .frame(width: 180, alignment: .trailing)
                        .axLeaf("General.Picker.SeveralFilesPolicy")
                    }
                    .help("When you drop files on the window, the card you drop them on decides.")
                }
            }

            SettingsSection("When a transcription finishes") {
                SettingRow("Play a sound", description: "For several files, once at the end.") {
                    Toggle("", isOn: $settings.playSoundWhenFinished).labelsHidden()
                        .axLeaf("General.Toggle.PlaySoundWhenFinished")
                }
                SettingRow("Show a notification",
                           description: "Only while Parola is in the background. For several files, once at the end.") {
                    HStack(spacing: 8) {
                        Toggle("", isOn: $settings.notifyWhenFinished).labelsHidden()
                            .axLeaf("General.Toggle.NotifyWhenFinished")
                        Picker("", selection: $settings.notifyWhenFinishedMinutes) {
                            Text("Any length").tag(0)
                            Text("Longer than 1 minute").tag(1)
                            Text("Longer than 5 minutes").tag(5)
                            Text("Longer than 15 minutes").tag(15)
                            Text("Longer than 30 minutes").tag(30)
                        }
                        .labelsHidden()
                        .pickerStyle(.menu)
                        .frame(width: 180, alignment: .trailing)
                        .disabled(!model.settings.notifyWhenFinished)
                        .axLeaf("General.Picker.NotifyWhenFinishedMinutes")
                    }
                }
            }

            SettingsSection("Reading and playing") {
                SettingRow("Highlight the word being spoken") {
                    Toggle("", isOn: $settings.karaokeHighlight)
                        .labelsHidden()
                        .axLeaf("General.Toggle.KaraokeHighlight")
                }
                SettingRow("Double-click a word to play from it",
                           description: "A single click then only selects text.") {
                    Toggle("", isOn: $settings.seeksOnDoubleClick)
                        .labelsHidden()
                        .axLeaf("General.Toggle.SeekOnDoubleClick")
                }
                SettingRow("Always open transcripts in a new window",
                           description: "When you double-click one in the Library. With Option held, it always does.") {
                    Toggle("", isOn: $settings.openEntriesInNewWindow).labelsHidden()
                        .axLeaf("General.Toggle.OpenEntriesInNewWindow")
                }
            }

            SettingsSection("Titles and summaries") {
                SettingRow("Generate an AI title and summary",
                           description: "A short title and one line about each new transcript, by the AI you pick in AI Services.") {
                    Toggle("", isOn: $settings.generatesCardMetadata).labelsHidden()
                        .axLeaf("General.Toggle.GenerateCardMetadata")
                }
                SettingRow("Show the AI title instead of the file name") {
                    Toggle("", isOn: $settings.showAITitles).labelsHidden()
                        .axLeaf("General.Toggle.ShowAITitles")
                }
                SettingRow("Show the AI summary instead of the first lines") {
                    Toggle("", isOn: $settings.showAISummaries).labelsHidden()
                        .axLeaf("General.Toggle.ShowAISummaries")
                }
                SettingRow("Show titles in widgets",
                           description: "Off, desktop widgets show only the date and length of your newest transcript.") {
                    Toggle("", isOn: $showsTitlesInWidgets).labelsHidden()
                        .axLeaf("General.Toggle.ShowTitlesInWidgets")
                }
                SettingsFold("Write your own instructions", leaf: "General.Fold.Instructions") {
                    InstructionsField(
                        title: "Title instructions",
                        description: "Used instead of Parola's own for the title.",
                        prompt: "For example, mention the client's name.",
                        text: $settings.customTitlePrompt,
                        leaf: "General.TextField.CustomTitlePrompt"
                    )
                    InstructionsField(
                        title: "Summary instructions",
                        description: "Used instead of Parola's own for the one-line summary.",
                        prompt: "For example, keep numbers and dates.",
                        text: $settings.customSummaryPrompt,
                        leaf: "General.TextField.CustomSummaryPrompt"
                    )
                }
            }

            SettingsSection("Saved audio") {
                SettingRow("Keep only the transcript",
                           description: "Deletes the audio of each new recording or file a day after it's transcribed. Deleted audio can't be brought back.") {
                    Toggle("", isOn: Binding(get: { model.settings.removesTranscribedAudio }, set: { model.audioRemoval.setRemovesTranscribedAudio($0) }))
                        .labelsHidden()
                        .axLeaf("General.Toggle.RemovesTranscribedAudio")
                        .alert("Keep only the transcript?", isPresented: $audioRemoval.askingToRemoveTranscribedAudio) {
                            // Return leaves the audio alone: only a deliberate click turns this on.
                            Button("Cancel", role: .cancel) {}
                                .keyboardShortcut(.defaultAction)
                                .axLeaf("Alert.Button.KeepOnlyTranscriptCancel")
                            Button("Delete Audio After a Day", role: .destructive) { model.audioRemoval.confirmRemovingTranscribedAudio() }
                                .axLeaf("Alert.Button.KeepOnlyTranscriptConfirm")
                        } message: {
                            Text(model.audioRemoval.removingAudioQuestion)
                        }
                }
                .help("Without its audio, a recording can't be played or transcribed again. Transcripts already in your library keep theirs.")
                SettingRow("Delete audio after",
                           description: "Recordings transcribed before Parola had this setting keep their audio. The transcript always stays, and Parola asks before it starts.") {
                    Picker("", selection: Binding(
                        get: { model.audioRemoval.retention.days }, set: { model.audioRemoval.retention.choose(days: $0) }
                    )) {
                        ForEach(AudioRetention.dayChoices, id: \.self) { days in
                            Text(verbatim: Self.title(ofRetentionDays: days)).tag(days)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .frame(width: 180, alignment: .trailing)
                    .axLeaf("General.Picker.AudioRetention")
                }
                .help("Counts from the day a recording or file was added. Pinned ones, ones with favorites and ones you choose Keep Audio for stay. For older ones choose Delete Audio… in the Library.")
                if let progress = model.audioRemoval.retention.progress { retentionProgress(progress) }
            }

            SettingsSection("Tips") {
                SettingRow("Show tips",
                           description: "A short note when you first come across a feature, at most one a day.") {
                    Toggle("", isOn: $showsTips).labelsHidden()
                        .axLeaf("General.Toggle.ShowTips")
                }
                SettingRow("Tips you've seen", description: "Each one comes back once more.") {
                    Button("Show Tips Again") { model.showTipsAgain() }
                        .axLeaf("General.Button.ShowTipsAgain")
                }
            }
            ResetPaneButton(scope: .general)
        }
        .audioRetentionSheet(model.audioRemoval, inSettings: true)
    }

    private func retentionProgress(_ progress: AudioRetentionProgress) -> some View {
        SettingRow(titleVerbatim: Self.text(for: progress)) {
            Button("Stop") { model.audioRemoval.retention.stop() }
                .help(
                    progress.step == .reading
                        ? Text("Stops reading. Nothing is deleted.")
                        : Text("Stops here and sets Delete audio after back to Never. What is already deleted stays deleted.")
                )
                .axLeaf("General.Button.StopAudioRetention")
        }
    }

    static func text(for progress: AudioRetentionProgress, bundle: Bundle = .main) -> String {
        switch progress.step {
        case .reading: String(localized: "Reading \(progress.done) of \(progress.total)…", bundle: bundle)
        case .deleting: String(localized: "Deleting audio, \(progress.done) of \(progress.total)…", bundle: bundle)
        }
    }
}

/// A few lines of free text: the label and its note on top, the field across the whole row under them.
private struct InstructionsField: View {
    let title: LocalizedStringKey
    let description: LocalizedStringKey
    let prompt: LocalizedStringKey
    @Binding var text: String
    let leaf: String

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.tight) {
            VStack(alignment: .leading, spacing: DS.Spacing.hair) {
                Text(title)
                Text(description)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            TextField(title, text: $text, prompt: Text(prompt), axis: .vertical)
                .labelsHidden()
                .lineLimit(2...4)
                .multilineTextAlignment(.leading)
                .textFieldStyle(.roundedBorder)
                .axLeaf(leaf)
        }
    }
}
